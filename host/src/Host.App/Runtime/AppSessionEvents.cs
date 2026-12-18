using System.Text.Json.Nodes;
using Serilog;
using TVTouch.Host.App.Localization;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;
using TVTouch.Host.Overlay;

namespace TVTouch.Host.App.Runtime;

/// <summary>Nối sự kiện phiên Sensor với lớp phủ, cài đặt và giao diện.</summary>
public sealed class AppSessionEvents : SessionEvents
{
    private readonly HostRuntime _rt;
    private readonly OverlayController _overlay;

    /// <summary>Tạo.</summary>
    public AppSessionEvents(HostRuntime rt, OverlayController overlay)
    {
        _rt = rt;
        _overlay = overlay;
    }

    /// <inheritdoc />
    public override void StartCalibration(SensorSession session, string mode) => _overlay.StartCalibration();

    /// <inheritdoc />
    public override Task<CalibShownInfo> ShowCalibrationAsync(SensorSession session, CalibShowMessage message, CancellationToken ct)
        => _overlay.ShowCalibrationAsync(message, ct);

    /// <inheritdoc />
    public override void HideCalibration(SensorSession session) => _overlay.HideCalibration();

    /// <inheritdoc />
    public override void OnCalibrationResult(SensorSession session, CalibResultMessage message)
    {
        _overlay.ShowToast(message.Ok ? L.F("ToastCalibOk", message.RmsPx) : L.F("ToastCalibFail", message.Message ?? message.Reason ?? "?"));
        _rt.RaiseStatusChanged();
    }

    /// <inheritdoc />
    public override void OnSelectDisplay(SensorSession session, string displayId, double? diagonalInch)
        => _rt.SelectDisplay(displayId, diagonalInch, fromSensor: true);

    /// <inheritdoc />
    public override void OnConfig(SensorSession session, JsonObject? touch) => _rt.ApplySensorConfig(touch);

    /// <inheritdoc />
    public override void OnSensorState(SensorSession session, string state, string? reason)
    {
        if (state == "recalibrating") _overlay.ShowToast(L.ToastMoved);
        _rt.RaiseStatusChanged();
    }

    /// <inheritdoc />
    public override void OnStats(SensorSession session, StatsMessage stats) => _rt.RaiseStatusChanged();

    /// <inheritdoc />
    public override void OnSessionStarted(SensorSession session)
    {
        _overlay.SensorConnected = true;
        _overlay.ShowToast(L.F("ToastConnected", session.DeviceName));
        _rt.RaiseStatusChanged();
    }

    /// <inheritdoc />
    public override void OnSessionEnded(SensorSession session, string reason)
    {
        Log.Information("Session ended: {Reason}", reason);
        bool any = _rt.Server?.RunningSessions.Count > 0;
        _overlay.SensorConnected = any;
        _overlay.HideCalibration();
        if (!any && reason != "replaced") _overlay.ShowToast(L.ToastDisconnected);
        _rt.RaiseStatusChanged();
    }
}
