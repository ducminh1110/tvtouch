using Avalonia;
using Avalonia.Controls;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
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
        var shotDir = Environment.GetEnvironmentVariable("TVTOUCH_SCREENSHOT_DIR");
        if (!string.IsNullOrEmpty(shotDir)) _ = CaptureTabsAsync(shotDir);
    }

    /// <summary>Dev/tài liệu: chụp lần lượt mọi trang ra PNG (biến môi trường TVTOUCH_SCREENSHOT_DIR).</summary>
    private async Task CaptureTabsAsync(string dir)
    {
        Directory.CreateDirectory(dir);
        await Task.Delay(1500);
        if (Content is not TabControl tc) return;
        for (int i = 0; i < tc.ItemCount; i++)
        {
            tc.SelectedIndex = i;
            await Task.Delay(Environment.GetEnvironmentVariable("TVTOUCH_SCREENSHOT_DELAY") is { } d ? int.Parse(d) : 1200);
            await Dispatcher.UIThread.InvokeAsync(() =>
            {
                var size = new PixelSize((int)(Bounds.Width * 2), (int)(Bounds.Height * 2));
                using var bmp = new RenderTargetBitmap(size, new Vector(192, 192));
                bmp.Render(this);
                bmp.Save(Path.Combine(dir, $"host-page-{i}.png"));
            });
        }
        tc.SelectedIndex = 0;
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
