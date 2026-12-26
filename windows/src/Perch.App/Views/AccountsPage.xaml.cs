using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;

namespace Perch.Windows;

public partial class AccountsPage : UserControl
{
    public AccountsPage()
    {
        InitializeComponent();
    }

    private void ShowWaiting(object sender, RoutedEventArgs e)
    {
        if (DataContext is not PanelModel model || !model.HasWaiting)
            return;
        var menu = new ContextMenu
        {
            PlacementTarget = WaitingButton,
            Placement = PlacementMode.Bottom,
            Template = (ControlTemplate)FindResource("WaitingMenu")
        };
        foreach (var group in model.WaitingSessions.GroupBy(row => row.Account))
        {
            var label = $"{PanelModel.Label(group.Key.Value.App)} · {group.Key.Name}";
            if (menu.Items.Count > 0)
                menu.Items.Add(new Separator());
            menu.Items.Add(new MenuItem { Header = MenuText(label), IsEnabled = false, ToolTip = label });
            foreach (var row in group)
            {
                var item = new MenuItem
                {
                    Header = MenuText(row.Title),
                    ToolTip = new TextBlock { Text = row.Title, TextWrapping = TextWrapping.Wrap, MaxWidth = 360 },
                    Command = model.WaitingCommand(row)
                };
                AutomationProperties.SetName(item, $"{label}，{row.Title}");
                menu.Items.Add(item);
            }
        }
        menu.IsOpen = true;
    }

    // TextBlock keeps underscores in literal session titles.
    private static TextBlock MenuText(string text) => new()
    {
        Text = text, MaxWidth = 270, TextWrapping = TextWrapping.NoWrap,
        TextTrimming = TextTrimming.CharacterEllipsis
    };
}
