using System;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using Perch.Windows;

internal static class WaitingReaderTests
{
    public static void Run(string root)
    {
        var home = Directory.CreateDirectory(Path.Combine(root, "waiting-fixture")).FullName;
        const string first = "11111111-1111-1111-1111-111111111111";
        const string second = "22222222-2222-2222-2222-222222222222";
        const string badTime = "33333333-3333-3333-3333-333333333333";
        var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        var title = new string('长', 150) + "标题";
        Create(Path.Combine(home, "state_5.sqlite"), $"""
            CREATE TABLE threads(id TEXT,title TEXT,updated_at INTEGER,cwd TEXT,rollout_path TEXT,source TEXT,archived INTEGER,agent_path TEXT);
            INSERT INTO threads VALUES('{first}','one',{now},'','','exec',0,NULL),
                ('{second}','{title}',{now},'','','exec',0,NULL),
                ('{badTime}','bad',9223372036854775807,'','','exec',0,NULL);
            """);
        Create(Path.Combine(home, "thread_history_1.sqlite"), $$"""
            CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,status TEXT,rollout_ordinal INTEGER);
            CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_type TEXT,item_json TEXT,rollout_ordinal INTEGER);
            INSERT INTO thread_turns VALUES('{{first}}','a','inProgress',1),('{{second}}','b','inProgress',1);
            INSERT INTO thread_items VALUES
                ('{{first}}','a','mcpToolCall','{"tool":"request_user_input","status":"inProgress"}',1),
                ('{{first}}','a','dynamicToolCall','{broken',2),
                ('{{second}}','b','dynamicToolCall','{"tool":"request_user_input","status":"inProgress"}',1);
            """);
        var data = Sessions.Read(new Account { SessionRoot = home, ProfilePath = home }, new Clients());
        if (data.Sessions.Count != 2 || data.Sessions[0].Id != second || data.Sessions[0].Title != title
            || data.Sessions[0].Status != "等待输入" || data.Sessions[1].Id != first || data.Sessions[1].Status != "运行中")
            throw new Exception("A corrupt newest call must neither revive an older prompt nor hide other threads: " + data.Detail);
        var folder = Directory.CreateDirectory(Path.Combine(home, "local-agent-mode-sessions")).FullName;
        File.WriteAllText(Path.Combine(folder, "bad.json"), """{"id":"bad","lastActivityAt":9223372036854775807}""");
        File.WriteAllText(Path.Combine(folder, "good.json"), """{"id":"good","status":"completed"}""");
        if (Sessions.ReadClaude(home, true).Single().Id != "good")
            throw new Exception("Malformed Claude timestamps must not hide other sessions");
        Console.WriteLine("PASS: invalid newest tool JSON, per-record timestamps, waiting order and full titles");
    }

    private static void Create(string path, string sql)
    {
        if (sqlite3_open_v2(path, out var db, 6, 0) != 0)
            throw new IOException("Cannot create fixture");
        try
        {
            if (sqlite3_exec(db, sql, 0, 0, 0) != 0)
                throw new IOException("Cannot seed fixture");
        }
        finally { sqlite3_close(db); }
    }

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string path, out nint db, int flags, nint vfs);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_exec(nint db, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, nint callback, nint data, nint error);
    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_close(nint db);
}
