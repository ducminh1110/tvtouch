using Avalonia;
using Avalonia.Controls;
using Avalonia.Platform;
using Avalonia.Threading;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Runtime;

namespace TVTouch.Host.App.UI;

/// <summary>Biểu tượng khay: trạng thái, bật/tắt chạm, hiệu chuẩn lại, mở cài đặt, thoát (spec 6.6).</summary>
public sealed class TrayController : IDisposable
{
    private readonly HostRuntime _rt;
    private readonly TrayIcon _tray;
    private readonly NativeMenuItem _status;
    private readonly NativeMenuItem _toggle;

    /// <summary>Tạo.</summary>
    public TrayController(Application app, HostRuntime rt, Action open, Action quit)
    {
        _rt = rt;
        _status = new NativeMenuItem { IsEnabled = false };
        _toggle = new NativeMenuItem
        {
            Header = rt.HotkeyRegistered ? L.TrayToggle : L.TrayToggleNoHotkey,
            ToggleType = NativeMenuItemToggleType.CheckBox,
        };
        _toggle.Click += (_, _) => rt.ToggleTouch();
        var recal = new NativeMenuItem { Header = L.BtnCalibrate };
        recal.Click += (_, _) => rt.RequestRecalibration();
        var openItem = new NativeMenuItem { Header = L.TrayOpen };
        openItem.Click += (_, _) => open();
        var quitItem = new NativeMenuItem { Header = L.TrayQuit };
        quitItem.Click += (_, _) => quit();
        var menu = new NativeMenu();
        foreach (var i in new NativeMenuItemBase[] { _status, new NativeMenuItemSeparator(), _toggle, recal, openItem, new NativeMenuItemSeparator(), quitItem })
            menu.Add(i);
        _tray = new TrayIcon
        {
            Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://TVTouchHost/Assets/tray.png"))),
            Menu = menu,
            IsVisible = true,
        };
        _tray.Clicked += (_, _) => open();
        TrayIcon.SetIcons(app, [_tray]);
        rt.StatusChanged += () => Dispatcher.UIThread.Post(Update);
        Update();
    }

    private void Update()
    {
        var sessions = _rt.Server?.RunningSessions ?? [];
        string status = sessions.Count > 0 ? L.F("StatusConnected", string.Join(", ", sessions.Select(s => s.DeviceName))) : L.StatusWaiting;
        if (!_rt.Pipeline.Enabled) status = L.StatusTouchOff + " · " + status;
        _status.Header = status;
        _tray.ToolTipText = "TVTouch Host — " + status;
        _toggle.IsChecked = _rt.Pipeline.Enabled;
    }

    /// <inheritdoc />
    public void Dispose()
    {
        _tray.IsVisible = false;
        _tray.Dispose();
    }
}
