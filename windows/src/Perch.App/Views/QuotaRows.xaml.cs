using System;
using System.ComponentModel;
using System.Windows.Controls;
using System.Windows.Threading;

namespace Perch.Windows;

public partial class QuotaRows : UserControl
{
    private readonly DispatcherTimer timer = new();
    private AccountModel? account;

    public QuotaRows()
    {
        InitializeComponent();
        timer.Tick += (_, _) => UpdateClock();
        Loaded += (_, _) => Observe();
        Unloaded += (_, _) => Observe(false);
        IsVisibleChanged += (_, _) => Observe();
        DataContextChanged += (_, _) => Observe();
    }

    private void Observe(bool active = true)
    {
        if (account != null) account.PropertyChanged -= AccountChanged;
        account = active && IsLoaded && IsVisible ? DataContext as AccountModel : null;
        if (account != null) account.PropertyChanged += AccountChanged;
        UpdateClock();
    }

    private void AccountChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName == nameof(AccountModel.Quotas)) UpdateClock();
    }

    // Only redraw existing readings. The panel owns all service requests.
    private void UpdateClock()
    {
        timer.Stop();
        if (account == null) return;
        var now = DateTimeOffset.UtcNow;
        TimeSpan? next = null;
        foreach (var row in account.Quotas)
        {
            row.Update(row.Value, now);
            if (row.Value.Resets is not { } at || at <= now) continue;
            var left = at - now;
            var delay = left.TotalDays >= 1 ? left - TimeSpan.FromSeconds(86399)
                : left.TotalSeconds > 30 ? TimeSpan.FromSeconds(30) : left;
            if (next == null || delay < next) next = delay;
        }
        if (next is not { } interval) return;
        timer.Interval = TimeSpan.FromMilliseconds(Math.Clamp(Math.Ceiling(interval.TotalMilliseconds), 1, int.MaxValue));
        timer.Start();
    }
}
