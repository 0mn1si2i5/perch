using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Perch.Windows;

internal static class WaitingPanelTests
{
    private static void Check(bool value, string message)
    {
        if (!value) throw new Exception(message);
    }

    public static void Run(string root)
    {
        using var model = new PanelModel(new Store(Path.Combine(root, "waiting-panel")), true);
        model.Ready();
        var store = model.Store;
        store.Preferences.Collapsed.Add("codex");
        store.Preferences.GroupOrder.Reverse();
        model.MergeAccounts();
        var first = model.WaitingSessions.First();
        Check(model.WaitingLabel == "待回应 3" && first.Account.Value.App == "claude"
            && model.WaitingSessions.Count(s => s.Account.Value.App == "codex") == 2,
            "Include collapsed clients in saved order, excluding running and recent sessions");
        var page = new AccountsPage { DataContext = model };
        var button = (Button)page.FindName("WaitingButton");
        var row = new SessionRow { DataContext = first };
        var host = new Window { Content = new StackPanel { Children = { page, row } },
            Width = 340, Height = 600, ShowActivated = false, Left = -10000, Top = -10000 };
        host.Show();
        try
        {
            host.UpdateLayout();
            var open = (Button)row.Content;
            Check(button.IsVisible && open.Focusable && KeyboardNavigation.GetAcceptsReturn(open)
                && open.Command == first.Open && DragSupport.GetEnabled(open) && DragSupport.GetTarget(open)
                && row.ContextMenu != null, "Session keeps native keyboard activation, drag and context menu");
            var title = (TextBlock)((Grid)open.Content).Children[1];
            title.Text = new string('长', 120);
            host.UpdateLayout();
            Check(title.ActualHeight > title.LineHeight && title.ActualHeight <= title.LineHeight * 2 + 1,
                "Long titles wrap to two lines without growing the row further");
            model.MergeAccounts();
            Check(ReferenceEquals(first, model.WaitingSessions[0]), "Polling preserves row identity");
            var command = model.WaitingCommand(first);
            var profile = first.Account.Value.ProfilePath;
            first.Account.Value.ProfilePath += "-changed";
            command.Execute(null);
            Check(!model.HasMessage, "An old menu cannot open a different profile");
            first.Account.Value.ProfilePath = profile;
            command.Execute(null);
            Check(model.Message.Contains("演示模式"), "Waiting rows use the normal session command");
            model.ClearMessage.Execute(null);
            store.Accounts.Clear();
            model.MergeAccounts();
            host.UpdateLayout();
            command.Execute(null);
            Check(!model.HasWaiting && !button.IsVisible && !model.HasMessage, "No stale entry after removal");
        }
        finally { host.Close(); }
        Console.WriteLine("PASS: waiting menu order, keyboard, drag, two-line title and stale selections");
    }
}
