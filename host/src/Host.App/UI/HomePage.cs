using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Threading;
using Serilog;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Runtime;
using TVTouch.Host.Overlay;

namespace TVTouch.Host.App.UI;

/// <summary>Trang chủ: trạng thái, mã QR ghép đôi, mã 6 số (kém an toàn hơn), hiệu chuẩn (spec 6.7.1).</summary>
internal sealed class HomePage : UserControl
{
    private readonly HostRuntime _rt;
    private readonly TextBlock _status = Ui.Text("", 16, FontWeight.SemiBold);
    private readonly TextBlock _warn = Ui.Text("", 13);
    private readonly Image _qr = new() { Width = 260, Height = 260, HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Left };
    private readonly TextBlock _code = Ui.Text("", 18, FontWeight.Bold);
    private readonly TextBlock _address = Ui.Text("", 12);
    private string? _qrText;

    public HomePage(HostRuntime rt)
    {
        _rt = rt;
        _warn.Foreground = Brushes.OrangeRed;
        Content = Ui.Scroll(Ui.Column(
            _status, _warn,
            Ui.Header(L.PairTitle),
            Ui.Text(L.PairQrHint),
            _qr,
            _address,
            _code,
            Ui.Text(L.PairCodeWeaker, 12),
            Ui.Row(Ui.Btn(L.BtnCalibrate, rt.RequestRecalibration), Ui.Btn(L.BtnNewQr, () => { rt.Pairing.RotateQr(); Refresh(); }))));
        rt.StatusChanged += () => Dispatcher.UIThread.Post(Refresh);
        var timer = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) => RefreshCode());
        timer.Start();
        Refresh();
    }

    private void Refresh()
    {
        var sessions = _rt.Server?.RunningSessions ?? [];
        _status.Text = (_rt.Pipeline.Enabled ? "" : L.StatusTouchOff + " · ") +
            (sessions.Count > 0 ? L.F("StatusConnected", string.Join(", ", sessions.Select(s => s.DeviceName))) : L.StatusWaiting);
        var warnings = new List<string>();
        if (_rt.InjectorError is { } e) warnings.Add(L.F("StatusInjectorFailed", e) + " " + (OperatingSystem.IsLinux() ? L.LinuxUinput : ""));
        if (OperatingSystem.IsMacOS() && !TVTouch.Host.Injection.MacOS.MacAccessibility.IsTrusted(false)) warnings.Add(L.MacAccessibility);
        if (_rt.BindError is { } b) warnings.Add(L.F("StatusBindError", b));
        _warn.Text = string.Join("\n", warnings);
        _warn.IsVisible = warnings.Count > 0;

        try
        {
            var uri = _rt.CurrentPairingUri;
            var text = uri.Build();
            if (text != _qrText)
            {
                _qrText = text;
                _qr.Source = QrModules.CreateBitmap(text, 8);
            }
            _address.Text = L.F("PairAddress", $"{uri.Host}:{uri.Port}");
        }
        catch (Exception ex) { Log.Warning(ex, "Cannot render pairing QR"); }
        RefreshCode();
    }

    private void RefreshCode()
    {
        var left = _rt.Pairing.CodeRemaining;
        _code.Text = L.F("PairCode", _rt.Pairing.CurrentCode, $"{(int)left.TotalMinutes}:{left.Seconds:00}");
    }
}
