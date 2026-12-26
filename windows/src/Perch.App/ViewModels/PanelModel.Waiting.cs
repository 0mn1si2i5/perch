using System.Collections.ObjectModel;
using System.Linq;

namespace Perch.Windows;

public sealed partial class PanelModel
{
    public ObservableCollection<SessionModel> WaitingSessions { get; } = [];
    public bool HasWaiting => WaitingSessions.Count != 0;
    public string WaitingLabel => $"待回应 {WaitingSessions.Count}";

    private void MergeWaitingSessions()
    {
        // Active already follows the account's saved order, even in collapsed groups.
        int previous = WaitingSessions.Count;
        Merge(WaitingSessions, Groups.SelectMany(g => g.Accounts)
            .SelectMany(a => a.Active).Where(s => s.Status == "等待输入"));
        if (previous != WaitingSessions.Count)
        {
            Changed(nameof(HasWaiting));
            Changed(nameof(WaitingLabel));
        }
    }

    public Command WaitingCommand(SessionModel row)
    {
        // The menu stays in place while polling. Account paths can change in place.
        var account = row.Account.Value;
        var identity = (account.Id, account.App, account.ProfilePath, account.SessionRoot);
        return new Command(() =>
        {
            if (identity == (account.Id, account.App, account.ProfilePath, account.SessionRoot)
                && Store.Accounts.Contains(account) && WaitingSessions.Contains(row)
                && snapshots.TryGetValue(account.Id, out var current)
                && current.Sessions.Any(s => s.Id == row.Value.Id && s.Status == "等待输入"))
                row.Open.Execute(null);
        });
    }
}
