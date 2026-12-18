using Avalonia.Controls;
using Avalonia.Threading;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Runtime;

namespace TVTouch.Host.App.UI;

/// <summary>Thiết bị đã ghép: đổi tên, thu hồi (spec 6.7.2).</summary>
internal sealed class DevicesPage : UserControl
{
    private readonly HostRuntime _rt;
    private readonly StackPanel _list = new() { Spacing = 10 };

    public DevicesPage(HostRuntime rt)
    {
        _rt = rt;
        Content = Ui.Scroll(Ui.Column(Ui.Header(L.TabDevices), _list));
        rt.Store.Changed += () => Dispatcher.UIThread.Post(Rebuild);
        Rebuild();
    }

    private void Rebuild()
    {
        _list.Children.Clear();
        var devices = _rt.Store.List();
        if (devices.Count == 0) { _list.Children.Add(Ui.Text(L.DevicesEmpty)); return; }
        foreach (var d in devices)
        {
            var name = new TextBox { Text = d.DeviceName, Width = 260 };
            string id = d.DeviceId;
            _list.Children.Add(new Border
            {
                BorderThickness = new Avalonia.Thickness(1), BorderBrush = Avalonia.Media.Brushes.Gray, CornerRadius = new Avalonia.CornerRadius(6),
                Padding = new Avalonia.Thickness(12),
                Child = new StackPanel
                {
                    Spacing = 6,
                    Children =
                    {
                        Ui.Row(name,
                            Ui.Btn(L.Rename, () => { if (!string.IsNullOrWhiteSpace(name.Text)) _rt.Pairing.Rename(id, name.Text!.Trim()); }),
                            Ui.Btn(L.Revoke, () => _rt.Pairing.Revoke(id))),
                        Ui.Text(L.F("DevicePaired", d.PairedAt.ToLocalTime(), d.LastSeen?.ToLocalTime().ToString("g") ?? L.Never), 12),
                    },
                },
            });
        }
    }
}
