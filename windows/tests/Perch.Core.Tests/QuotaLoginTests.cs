using System;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using Perch.Windows;

internal static class QuotaLoginTests
{
    public static async Task Run()
    {
        var root = Path.Combine(Path.GetTempPath(), "perch-quota-" + Guid.NewGuid().ToString("N"));
        try
        {
            foreach (var app in new[] { "claude", "codex" })
                await CheckLogin(app, Path.Combine(root, app));
            Console.WriteLine("PASS: Claude and Codex login changes, throttling, history and outstanding requests");
        }
        finally
        {
            if (Directory.Exists(root)) Directory.Delete(root, true);
        }
    }

    private static async Task CheckLogin(string app, string root)
    {
        var account = new Account { App = app, ProfilePath = root, SessionRoot = Path.Combine(root, "home") };
        Directory.CreateDirectory(Path.Combine(account.SessionRoot, "sessions"));
        var config = app == "claude" ? Path.Combine(root, "config.json") : Path.Combine(account.SessionRoot, "auth.json");
        void Login(string owner) => File.WriteAllText(config, app == "claude"
            ? JsonSerializer.Serialize(new { lastKnownAccountUuid = owner })
            : JsonSerializer.Serialize(new { tokens = new { account_id = owner } }));

        void History(int used, DateTimeOffset time)
        {
            if (app == "claude")
                File.WriteAllText(Path.Combine(root, "plan-usage-history.json"), JsonSerializer.Serialize(new
                {
                    samples = new[] { new { t = time.ToUnixTimeMilliseconds(), org = "shared", u = new { fh = used } } }
                }));
            else
                File.WriteAllText(Path.Combine(account.SessionRoot, "sessions", "fixture.jsonl"), JsonSerializer.Serialize(new
                {
                    timestamp = time, payload = new { type = "token_count", rate_limits = new { primary = new { window_minutes = 300, used_percent = used } } }
                }));
        }

        static Quota Live(int used) => new([new("5h", used, null)], DateTimeOffset.UtcNow, "live");
        var calls = 0;
        Func<Task<Quota>> query = () => throw new IOException("HTTP 429");
        var service = new QuotaService(new Clients(), nativeQuery: _ => { calls++; return query(); });
        void Check(bool condition, string reason)
        {
            if (!condition) throw new Exception(app + ": " + reason);
        }

        Login("alpha");
        History(31, DateTimeOffset.UtcNow.AddMinutes(-1));
        await service.Refresh(account);
        Check(service.Get(account)?.Windows.Single().Used == 31, "First login can use its local history");
        await service.Refresh(account, true);
        Check(calls == 1, "Manual refresh must respect the same login's rate limit");
        Login("bravo");
        Check(service.Get(account) == null && service.Get(account.Id) == null && calls == 1,
            "Display invalidates the old quota without querying");
        query = () => throw new IOException("offline");
        await service.Refresh(account);
        await service.Refresh(account, true);
        Check(calls == 3 && service.Get(account)?.Windows.Count == 0, "No inherited limit or pre-switch history");
        var before = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        while (DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() == before) await Task.Delay(1);
        History(66, DateTimeOffset.UtcNow);
        await service.Refresh(account, true);
        Check(service.Get(account)?.Windows.Single().Used == 66, "New history is eligible after a switch");

        Login("alpha");
        query = () => Task.FromResult(Live(18));
        await service.Refresh(account);
        await service.Refresh(account);
        Check(calls == 5 && service.Get(account)?.Windows.Single().Used == 18, "Same-login freshness is preserved");
        Login("bravo");
        query = () => throw new IOException("offline");
        await service.Refresh(account);
        Check(calls == 6 && service.Get(account)?.Windows.Count == 0, "Refresh checks identity before freshness");

        var old = new TaskCompletionSource<Quota>(TaskCreationOptions.RunContinuationsAsynchronously);
        query = () => old.Task;
        var pending = service.Refresh(account, true);
        Login("alpha");
        Check(service.Get(account) == null && !service.IsBusy(account.Id), "A new login is not busy");
        Login("bravo");
        var current = new TaskCompletionSource<Quota>(TaskCreationOptions.RunContinuationsAsynchronously);
        query = () => current.Task;
        var fresh = service.Refresh(account);
        old.SetResult(Live(93));
        await pending;
        Check(service.Get(account) == null && service.IsBusy(account.Id), "Discard old success and leave the new request busy");
        current.SetResult(Live(14));
        await fresh;
        Check(service.Get(account)?.Windows.Single().Used == 14, "Current request owns the result");

        query = () => { Login("alpha"); throw new IOException("HTTP 429"); };
        await service.Refresh(account, true);
        Check(service.Get(account.Id) == null, "Recheck the login at failure even without a display poll");
        query = () => Task.FromResult(Live(49));
        await service.Refresh(account);
        Check(service.Get(account)?.Windows.Single().Used == 49, "Old 429 cannot throttle the new login");
        query = () => { Login("bravo"); return Task.FromResult(Live(89)); };
        await service.Refresh(account, true);
        Check(service.Get(account.Id) == null, "Recheck the login at success even without a display poll");

        query = () => Task.FromResult(Live(22));
        File.SetLastWriteTimeUtc(config, DateTime.UtcNow.AddMinutes(-1));
        await service.Refresh(account);
        Check(service.Get(account)?.Windows.Single().Used == 22, "Stable display can reuse a local login marker");
        File.WriteAllText(config, "{");
        Check(service.Get(account) == null, "Unreadable login clears the display");
        Login("alpha");
        query = () => throw new IOException("offline");
        await service.Refresh(account, true);
        Check(service.Get(account)?.Windows.Count == 0, "Recovering a login cannot revive another owner's history");
        Login("bravo");
        var removed = new TaskCompletionSource<Quota>(TaskCreationOptions.RunContinuationsAsynchronously);
        query = () => removed.Task;
        var abandoned = service.Refresh(account);
        service.Clear(account.Id);
        removed.SetResult(Live(99));
        await abandoned;
        Check(service.Get(account.Id) == null, "Clear invalidates outstanding requests");
    }
}
