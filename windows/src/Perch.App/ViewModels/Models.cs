using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.Linq;
using System.Runtime.CompilerServices;
using System.Windows.Input;
using System.Windows.Media;

namespace Perch.Windows;

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;
    protected void Changed([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));
    protected bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value))
            return false;
        field = value;
        Changed(name);
        return true;
    }

    public static void Merge<T>(ObservableCollection<T> target, IEnumerable<T> ordered)
    {
        var items = ordered.ToList();
        foreach (var item in target.ToArray())
            if (!items.Contains(item))
                target.Remove(item);
        for (int i = 0; i < items.Count; i++)
        {
            int existing = target.IndexOf(items[i]);
            if (existing < 0)
                target.Insert(i, items[i]);
            else if (existing != i)
                target.Move(existing, i);
        }
    }
}

public sealed class Command(Action action, Func<bool>? can = null) : ICommand
{
    public bool CanExecute(object? parameter) => can?.Invoke() ?? true;
    public void Execute(object? parameter) => action();
    public event EventHandler? CanExecuteChanged { add => CommandManager.RequerySuggested += value; remove => CommandManager.RequerySuggested -= value; }
}

public sealed class QuotaRowModel : Observable
{
    public QuotaWindow Value { get; private set; } = new("", 0, null);
    public bool Placeholder { get; init; }
    public string Label => Value.Name switch
    {
        "5h" => "5 小时",
        "周" => "每周",
        "1天" => "每天",
        "Sonnet 周" => "Sonnet · 每周",
        "Opus 周" => "Opus · 每周",
        _ => Value.Name
    };
    public bool HasReading { get; private set; }
    public double Remaining => HasReading ? Math.Clamp(100 - Value.Used, 0, 100) : 0;
    public double Fraction => Remaining / 100;
    public string Percent => HasReading ? "剩余 " + Format(Remaining) : Placeholder ? "暂无数据" : "已重置";
    public string ColorKey => !HasReading ? "TextSecondary" : Remaining <= 10 ? "Red" : "TextPrimary";
    public string Reset { get; private set; } = "";
    public string? Tip => Placeholder ? "本地记录无法确认当前 5 小时用量。点击账号旁的刷新按钮同步。"
        : !HasReading ? null
        : $"{Label} · 已用 {Format(Value.Used)}，剩余 {Format(Remaining)}\n" +
            (Value.Resets is { } at ? $"重置时间 {at.ToLocalTime():yyyy-MM-dd HH:mm:ss zzz}" : "重置时间未知");

    private static string Format(double percent) => percent switch
    {
        > 0 and < 1 => "<1%",
        > 99 and < 100 => ">99%",
        _ => $"{Math.Round(percent)}%"
    };

    private static string Countdown(DateTimeOffset at, DateTimeOffset now)
    {
        var left = at - now;
        if (left.TotalDays >= 1)
        {
            var local = at.ToLocalTime();
            return $"周{"日一二三四五六"[(int)local.DayOfWeek]} {local:HH:mm} 重置";
        }
        if (left.TotalMinutes < 1) return "不到1分钟后重置";
        if (left.Hours == 0) return $"{left.Minutes}分钟后重置";
        return left.Minutes == 0 ? $"{left.Hours}小时后重置" : $"{left.Hours}小时{left.Minutes}分后重置";
    }

    public void Update(QuotaWindow value) => Update(value, DateTimeOffset.UtcNow);

    public void Update(QuotaWindow value, DateTimeOffset now)
    {
        bool hasReading = !Placeholder && (value.Resets == null || value.Resets > now);
        string reset = !hasReading ? "用量待更新" : value.Resets is { } at ? Countdown(at, now) : "重置时间未知";
        if (Value != value || HasReading != hasReading)
        {
            Value = value;
            HasReading = hasReading;
            Reset = reset;
            Changed(string.Empty);
        }
        else if (Reset != reset)
        {
            Reset = reset;
            Changed(nameof(Reset));
        }
    }
}

public sealed class SessionModel : Observable
{
    public AccountModel Account
    {
        get;
    }
    public Session Value
    {
        get; private set;
    }
    public string Title => Value.Title;
    public string Status => Value.Status;
    public string Time => Relative(Value.Updated);
    public string Symbol => Status switch
    {
        "运行中" => "●",
        "等待输入" => "◉",
        "已完成" => "✓",
        "遇到问题" or "已停止" => "!",
        _ => "·"
    };
    public string ColorKey => Status switch
    {
        "运行中" or "已完成" => "StatusGreen",
        "等待输入" => "Amber",
        "遇到问题" or "已停止" => "Red",
        _ => "TextSecondary"
    };
    public string Tip => $"{Status} · {Value.Updated.LocalDateTime:M/d HH:mm}\n{Value.Cwd}";
    public Command Open
    {
        get;
    }

    public SessionModel(AccountModel account, Session value)
    {
        Account = account;
        Value = value;
        Open = new Command(() => account.Owner.Run(() => account.Owner.OpenSession(account.Value, Value)));
    }

    public void Update(Session value)
    {
        if (Value != value)
        {
            Value = value;
            Changed(nameof(Title));
            Changed(nameof(Status));
            Changed(nameof(Symbol));
            Changed(nameof(ColorKey));
            Changed(nameof(Tip));
        }

        Changed(nameof(Time));
    }

    public static string Relative(DateTimeOffset date)
    {
        var age = DateTimeOffset.UtcNow - date;
        return age.TotalMinutes < 1 ? "刚刚" : age.TotalHours < 1 ? $"{(int)age.TotalMinutes} 分钟前" : age.TotalDays < 1 ? $"{(int)age.TotalHours} 小时前" : $"{(int)age.TotalDays} 天前";
    }
}

public sealed record WalletRowModel(WalletBalance Value)
{
    public string Label => Value.Kind + " · " + Value.Currency;
    public string Amount => Value.Amount.ToString("0.############################", CultureInfo.InvariantCulture);
}

public sealed record InsightsAgentRowModel(InsightsAgent Value)
{
    public string NameText => Value.Role == "historical" ? Value.Name + "（历史）" : Value.Name;
    public string CountText => Value.Subagents is > 0 ? $"{Value.Sessions} 会话 / {Value.Subagents} 子代理" : $"{Value.Sessions} 会话";
    public string RatesText => FormatRates(Value.CacheHitRate, Value.ErrorRate);
    public bool HasRates => RatesText.Length > 0;

    public static string FormatRates(double? cacheHitRate, double? errorRate)
    {
        var parts = new List<string>(2);
        if (cacheHitRate.HasValue)
            parts.Add($"缓存命中 {cacheHitRate.Value * 100:0.0}%");
        if (errorRate.HasValue)
            parts.Add($"错误率 {errorRate.Value * 100:0.0}%");
        return string.Join(" · ", parts);
    }
}

public sealed class AccountModel : Observable
{
    public PanelModel Owner
    {
        get;
    }
    public Account Value
    {
        get;
    }

    private readonly Dictionary<string, SessionModel> sessions = [];
    public ObservableCollection<SessionModel> Active { get; } = [];
    public ObservableCollection<SessionModel> Recent { get; } = [];
    public ObservableCollection<QuotaRowModel> Quotas { get; } = [];
    public ObservableCollection<WalletRowModel> Wallets { get; } = [];
    public ObservableCollection<WalletRowModel> ApiWallets { get; } = [];
    public bool HasWallets => Wallets.Count > 0;
    public bool HasApiBalance => quota?.ApiBalance != null;
    private bool apiBalanceExpanded;
    public bool ApiBalanceExpanded { get => apiBalanceExpanded; set => Set(ref apiBalanceExpanded, value); }
    public bool HasDshDetailsWithoutApi => IsDsh && !HasApiBalance;
    public bool IsDsh => Value.App == "dsh";
    public bool IsNative => !IsDsh;
    public string ApiBalanceSummary => quota?.ApiBalance is { } api && api.Balances.Any(w => w.Kind == "总额")
        ? string.Join(" / ", api.Balances.Where(w => w.Kind == "总额").Select(w =>
            (w.Currency == "CNY" ? "￥" : w.Currency == "USD" ? "$" : w.Currency + " ")
            + w.Amount.ToString("0.00##########################", CultureInfo.InvariantCulture))) + (api.Cached ? " · 缓存" : "")
        : busy ? "查询中…" : "暂不可用";
    public string ApiBalanceDetail => quota?.ApiBalance is { } api
        ? api.Detail + (api.Observed is { } at ? " · " + (api.Cached ? "缓存 · " : "更新 · ") + at.ToLocalTime().ToString("MM-dd HH:mm:ss", CultureInfo.InvariantCulture) : "") : "";

    private Snapshot snapshot = new(false, [], "", 0);
    private Quota? quota;
    private bool busy;
    public string Name => Value.Name;
    public bool Running => snapshot.Running;
    public bool Missing => Value.App != "dsh" && !System.IO.Directory.Exists(Value.ProfilePath);
    public string OpenLabel => Value.App == "dsh" ? Running ? "打开" : Value.Dsh?.Mode == "external" ? "连接" : "启动" : Missing ? "重新定位…" : Running ? "前台" : "启动";
    public string Empty => Missing ? "数据目录不存在" : snapshot.Sessions.Count == 0 ? Strings.Get("account.empty") : "";
    public string QuotaDetail => Quotas.Count > 0 ? "" : busy ? "查询中…" : Value.App != "dsh" && quota?.Detail.StartsWith("API Key", StringComparison.Ordinal) == true ? "不限" : quota?.Detail ?? "暂无数据";
    public bool HasQuotaDetail => QuotaDetail.Length > 0;
    public string SessionDetail => Value.App != "dsh" ? "" : snapshot.Cached ? "会话缓存" + (snapshot.Observed is { } at ? " · " + SessionModel.Relative(at) : "") + " · " + snapshot.Detail : snapshot.Detail;
    public bool HasSessionDetail => SessionDetail.Length > 0;
    public bool HasDivider => Active.Count > 0 && Recent.Count > 0;
    public bool HasEmpty => Empty.Length > 0;
    public bool ShowQuota => !Missing;
    public bool ShowQuotaDivider => ShowQuota && (Active.Count > 0 || Recent.Count > 0)
        && (Quotas.Count > 0 || HasQuotaDetail || HasWallets || HasApiBalance);
    public string Cache => quota?.Cached == true ? "缓存 · " + SessionModel.Relative(quota.Observed) : "";
    public string QuotaTip => quota?.Cached == true && IsNative
        ? $"缓存于 {quota.Observed.ToLocalTime():yyyy-MM-dd HH:mm:ss zzz}\n{quota.Detail}".TrimEnd()
        : quota?.Detail ?? "";

    public bool Busy
    {
        get => busy;
        set
        {
            if (Set(ref busy, value))
            {
                Changed(nameof(QuotaDetail));
                Changed(nameof(HasQuotaDetail));
                Changed(nameof(ApiBalanceSummary));
                CommandManager.InvalidateRequerySuggested();
            }
        }
    }

    public bool Expanded => Owner.Store.Preferences.ExpandedAccounts.Contains(Value.Id);
    public bool HasMore => snapshot.Sessions.Count(s => s.Status is not ("运行中" or "等待输入")) > 3;
    public string MoreLabel => Expanded ? "收起" : "更多";
    public Command Open
    {
        get;
    }
    public Command Refresh
    {
        get;
    }
    public Command More
    {
        get;
    }

    public AccountModel(PanelModel owner, Account account)
    {
        Owner = owner;
        Value = account;
        Open = new Command(() => owner.Run(() => owner.Demo ? DemoOpen() : Missing ? owner.Relocate(Value) : Value.App == "dsh" && Value.Dsh?.Mode == "external" && !Running ? owner.ReconnectDsh(Value) : owner.OpenClient(Value)));
        Refresh = new Command(() => owner.Run(() => owner.Refresh(Value)), () => !Busy && !Missing);
        More = new Command(() => owner.Run(() =>
        {
            if (!owner.Store.Preferences.ExpandedAccounts.Remove(Value.Id))
                owner.Store.Preferences.ExpandedAccounts.Add(Value.Id);
            owner.Store.Save();
            owner.MergeAccounts();
        }));
    }

    private System.Threading.Tasks.Task DemoOpen()
    {
        Owner.Notify("演示模式，不打开客户端。");
        return System.Threading.Tasks.Task.CompletedTask;
    }

    public void Update(Snapshot next, Quota? q)
    {
        if (snapshot.Running != next.Running)
        {
            snapshot = next;
            Changed(nameof(Running));
            Changed(nameof(OpenLabel));
        }
        else
            snapshot = next;
        bool quotaChanged = quota != q;
        if (quotaChanged)
        {
            quota = q;
            Changed(nameof(Cache));
            Changed(nameof(QuotaTip));
            Changed(nameof(QuotaDetail));
        }

        var rows = new List<QuotaRowModel>();
        if (Value.App == "claude" && q is { Cached: true, Windows.Count: > 0 } && !q.Windows.Any(w => w.Name == "5h"))
        {
            var placeholder = Quotas.FirstOrDefault(r => r.Placeholder) ?? new QuotaRowModel { Placeholder = true };
            placeholder.Update(new("5h", 0, null));
            rows.Add(placeholder);
        }
        foreach (var window in q?.Windows ?? [])
        {
            var row = Quotas.FirstOrDefault(r => !r.Placeholder && r.Value.Name == window.Name) ?? new QuotaRowModel();
            row.Update(window);
            rows.Add(row);
        }

        Merge(Quotas, rows);
        if (quotaChanged) Changed(nameof(Quotas));
        Merge(Wallets, (q?.Balances ?? []).Select(w => Wallets.FirstOrDefault(r => r.Value == w) ?? new WalletRowModel(w)));
        Merge(ApiWallets, (q?.ApiBalance?.Balances ?? []).Select(w => ApiWallets.FirstOrDefault(r => r.Value == w) ?? new WalletRowModel(w)));
        Changed(nameof(HasWallets));
        Changed(nameof(HasApiBalance));
        Changed(nameof(HasDshDetailsWithoutApi));
        Changed(nameof(ApiBalanceDetail));
        Changed(nameof(ApiBalanceSummary));
        var ordered = Ordering.Apply(next.Sessions, Owner.Store.Preferences.SessionOrder.GetValueOrDefault(Value.Id));
        var live = new List<SessionModel>();
        var stopped = new List<SessionModel>();
        foreach (var session in ordered)
        {
            if (!sessions.TryGetValue(session.Id, out var row))
                sessions[session.Id] = row = new SessionModel(this, session);
            row.Update(session);
            (session.Status is "运行中" or "等待输入" ? live : stopped).Add(row);
        }

        foreach (var id in sessions.Keys.Except(ordered.Select(s => s.Id)).ToArray())
            sessions.Remove(id);
        Merge(Active, live);
        Merge(Recent, stopped.Take(Expanded ? 15 : 3));
        Changed(nameof(Name));
        Changed(nameof(Missing));
        Changed(nameof(OpenLabel));
        Changed(nameof(Empty));
        Changed(nameof(QuotaDetail));
        Changed(nameof(HasQuotaDetail));
        Changed(nameof(HasDivider));
        Changed(nameof(ShowQuota));
        Changed(nameof(ShowQuotaDivider));
        Changed(nameof(HasEmpty));
        Changed(nameof(HasMore));
        Changed(nameof(MoreLabel));
        Changed(nameof(Cache));
        Changed(nameof(SessionDetail));
        Changed(nameof(HasSessionDetail));
    }
}

public sealed class GroupModel : Observable
{
    public PanelModel Owner
    {
        get;
    }
    public string App
    {
        get;
    }
    public string Name => ClientKinds.Label(App);
    public ImageSource? Icon => Owner.ClientIcon(App);
    public string Initial => Name[..1];
    public ObservableCollection<AccountModel> Accounts { get; } = [];
    public bool Expanded => !Owner.Store.Preferences.Collapsed.Contains(App);
    public string Count => Expanded ? "" : Accounts.Count.ToString();
    public Command Toggle
    {
        get;
    }

    public GroupModel(PanelModel owner, string app)
    {
        Owner = owner;
        App = app;
        Toggle = new Command(() => owner.Run(() =>
        {
            if (!owner.Store.Preferences.Collapsed.Remove(App))
                owner.Store.Preferences.Collapsed.Add(App);
            owner.Store.Save();
            Notify();
        }));
    }

    public void Notify()
    {
        Changed(nameof(Expanded));
        Changed(nameof(Count));
        Changed(nameof(Icon));
    }
}

public sealed record DiscoveredModel(string App, string Label, bool HasAccounts, Command Add, Command Dismiss);
