using Avalonia.Controls;
using Avalonia.Platform;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Runtime;

namespace TVTouch.Host.App.UI;

/// <summary>Cửa sổ chính với các trang (spec 6.7). Đóng = ẩn xuống khay.</summary>
public sealed class MainWindow : Window
{
    private readonly HostRuntime _rt;

    /// <summary>Cho phép đóng thật (khi thoát).</summary>
    public bool AllowClose { get; set; }

    /// <summary>Tạo.</summary>
    public MainWindow(HostRuntime rt)
    {
        _rt = rt;
        Title = L.AppTitle;
        Width = 820;
        Height = 680;
        MinWidth = 600;
        MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        try { Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://TVTouchHost/Assets/tvtouch.png"))); } catch { }
        Content = new TextBlock { Text = "…" };
        Opened += (_, _) => BuildPages();
    }

    private bool _built;

    /// <summary>Dựng trang sau khi runtime đã Start (Screens sẵn sàng).</summary>
    public void BuildPages()
    {
        if (_built) return;
        _built = true;
        Content = new TabControl
        {
            TabStripPlacement = Dock.Left,
            ItemsSource = new[]
            {
                new TabItem { Header = L.TabHome, Content = new HomePage(_rt) },
                new TabItem { Header = L.TabDevices, Content = new DevicesPage(_rt) },
                new TabItem { Header = L.TabDisplays, Content = new DisplaysPage(_rt) },
                new TabItem { Header = L.TabGestures, Content = new GesturesPage(_rt) },
                new TabItem { Header = L.TabDiagnostics, Content = new DiagnosticsPage(_rt) },
                new TabItem { Header = L.TabAbout, Content = new AboutPage() },
            },
        };
    }

    /// <inheritdoc />
    protected override void OnClosing(WindowClosingEventArgs e)
    {
        if (!AllowClose)
        {
            e.Cancel = true;
            Hide();
        }
        base.OnClosing(e);
    }
}
