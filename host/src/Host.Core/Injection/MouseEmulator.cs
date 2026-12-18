using Serilog;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Core.Injection;

/// <summary>Tuỳ chọn <see cref="MouseEmulator"/>.</summary>
public sealed class MouseEmulatorOptions
{
    /// <summary>Giữ yên bao lâu thì thành chuột phải (ms) — <c>macRightClickHoldMs</c>.</summary>
    public int RightClickHoldMs { get; set; } = 600;
    /// <summary>Đổi khoảng cách hai ngón quá tỉ lệ này ⇒ zoom — <c>macPinchThreshold</c>.</summary>
    public double PinchThreshold { get; set; } = 0.15;
    /// <summary>Vùng chết trước khi bắt đầu kéo (mm) — <c>touchSlopMm</c>.</summary>
    public double SlopMm { get; set; } = 4.0;
    /// <summary>Bán kính "giữ yên" (mm) — <c>dwellRadiusMm</c>.</summary>
    public double HoldRadiusMm { get; set; } = 8.0;
    /// <summary>Ngưỡng bắt đầu cuộn (mm).</summary>
    public double ScrollStartMm { get; set; } = 2.0;
    /// <summary>mm mỗi px của màn đích.</summary>
    public double MmPerPx { get; set; } = 0.5;
    /// <summary>Phím bổ trợ zoom (Cmd trên macOS, Ctrl nơi khác).</summary>
    public KeyModifiers ZoomModifier { get; set; } = KeyModifiers.Ctrl;
}

/// <summary>
/// Giả lập chuột từ dòng điểm chạm (spec 6.4 macOS, và chế độ Chuột mọi nền tảng), độc lập nền tảng:
/// <list type="bullet">
/// <item>Điểm đầu tiên = chuột trái. Nút trái chỉ được nhấn khi ngón đi quá vùng chết (kéo) hoặc khi nhấc lên (bấm),
/// nhờ vậy chạm 2 ngón / cử chỉ không sinh cú bấm trái thừa.</item>
/// <item>Giữ yên <see cref="MouseEmulatorOptions.RightClickHoldMs"/> ⇒ chuột phải.</item>
/// <item>Hai điểm: dịch trọng tâm ⇒ cuộn mượt (began/changed/ended); khoảng cách đổi quá ngưỡng ⇒ Cmd+/Cmd− (Ctrl trên Windows/Linux).</item>
/// </list>
/// </summary>
public sealed class MouseEmulator : ITouchInjector
{
    private static readonly ILogger Log = Serilog.Log.ForContext<MouseEmulator>();

    private enum Mode { Idle, One, Two, Drain }

    private readonly IMouseOutput _mouse;
    private readonly IKeyboardInjector? _keyboard;
    private readonly IClock _clock;
    private readonly Dictionary<int, (double X, double Y)> _active = new();
    private Mode _mode = Mode.Idle;
    private int _primaryId = -1;
    private bool _pendingPress, _leftDown, _rightDone;
    private (double X, double Y) _downPos, _lastPos;
    private long _downUs;
    private bool _scrolling;
    private (double X, double Y) _lastCentroid, _twoStartCentroid;
    private double _baselineDist;

    /// <summary>Tạo bộ giả lập.</summary>
    public MouseEmulator(IMouseOutput mouse, IKeyboardInjector? keyboard, IClock clock, MouseEmulatorOptions? options = null)
    {
        _mouse = mouse;
        _keyboard = keyboard;
        _clock = clock;
        Options = options ?? new MouseEmulatorOptions();
    }

    /// <summary>Tuỳ chọn.</summary>
    public MouseEmulatorOptions Options { get; }

    /// <inheritdoc />
    public string Name => "mouse-emulator(" + _mouse.Name + ")";

    /// <inheritdoc />
    public InjectorCapabilities Capabilities => InjectorCapabilities.MouseEmulation | InjectorCapabilities.HoverCursor | InjectorCapabilities.Cancel;

    /// <inheritdoc />
    public bool Initialize(InjectorContext context)
    {
        ApplyContext(context);
        bool ok = _mouse.Initialize(context);
        _keyboard?.Initialize();
        return ok;
    }

    /// <inheritdoc />
    public void UpdateContext(InjectorContext context)
    {
        ApplyContext(context);
        _mouse.UpdateContext(context);
    }

    private void ApplyContext(InjectorContext c)
    {
        Options.MmPerPx = c.MmPerPx > 0 ? c.MmPerPx : Options.MmPerPx;
        Options.RightClickHoldMs = c.Config.MacRightClickHoldMs;
        Options.PinchThreshold = c.Config.MacPinchThreshold;
        Options.SlopMm = c.Config.TouchSlopMm;
        Options.HoldRadiusMm = c.Config.DwellRadiusMm;
    }

    /// <inheritdoc />
    public void MoveCursor(double x, double y)
    {
        if (_mode == Mode.Idle) _mouse.MoveTo(x, y, false);
    }

    /// <inheritdoc />
    public void Inject(IReadOnlyList<TouchContact> contacts)
    {
        long now = _clock.NowUs;
        foreach (var c in contacts)
        {
            switch (c.Phase)
            {
                case ContactPhase.Down:
                    _active[c.Id] = (c.X, c.Y);
                    OnDown(c, now);
                    break;
                case ContactPhase.Update:
                    if (!_active.ContainsKey(c.Id)) { _active[c.Id] = (c.X, c.Y); OnDown(c with { Phase = ContactPhase.Down }, now); break; }
                    _active[c.Id] = (c.X, c.Y);
                    if (_mode == Mode.One && c.Id == _primaryId) OnPrimaryMove(c, now);
                    break;
                case ContactPhase.Up:
                    if (!_active.Remove(c.Id)) break;
                    OnUp(c);
                    break;
            }
        }
        if (_mode == Mode.Two && _active.Count >= 2) OnTwoFingerFrame();
        if (_active.Count == 0) _mode = Mode.Idle;
    }

    private void OnDown(TouchContact c, long now)
    {
        switch (_mode)
        {
            case Mode.Idle:
                _mode = Mode.One;
                _primaryId = c.Id;
                _pendingPress = true;
                _leftDown = _rightDone = false;
                _downPos = _lastPos = (c.X, c.Y);
                _downUs = now;
                _mouse.MoveTo(c.X, c.Y, false);
                break;
            case Mode.One:
                // Ngón thứ hai: kết thúc thao tác một ngón, chuyển sang cuộn/zoom.
                if (_leftDown) _mouse.ButtonUp(MouseButton.Left, _lastPos.X, _lastPos.Y);
                _pendingPress = _leftDown = false;
                EnterTwo();
                break;
            case Mode.Two:
            case Mode.Drain:
                break;
        }
    }

    private void EnterTwo()
    {
        _mode = Mode.Two;
        _scrolling = false;
        var (c, d) = CentroidAndDistance();
        _lastCentroid = _twoStartCentroid = c;
        _baselineDist = d;
    }

    private void OnPrimaryMove(TouchContact c, long now)
    {
        _lastPos = (c.X, c.Y);
        double movedMm = Dist(_downPos, _lastPos) * Options.MmPerPx;
        if (_pendingPress)
        {
            if (movedMm > Options.SlopMm)
            {
                _pendingPress = false;
                _leftDown = true;
                _mouse.ButtonDown(MouseButton.Left, _downPos.X, _downPos.Y);
                _mouse.MoveTo(c.X, c.Y, true);
                return;
            }
            if (!_rightDone && now - _downUs >= Options.RightClickHoldMs * 1000L)
            {
                _pendingPress = false;
                _rightDone = true;
                _mouse.ButtonDown(MouseButton.Right, _downPos.X, _downPos.Y);
                _mouse.ButtonUp(MouseButton.Right, _downPos.X, _downPos.Y);
                Log.Debug("Hold {Ms} ms -> right click", Options.RightClickHoldMs);
                return;
            }
            return;
        }
        _mouse.MoveTo(c.X, c.Y, _leftDown);
    }

    private void OnUp(TouchContact c)
    {
        if (_mode == Mode.One && c.Id == _primaryId)
        {
            if (_pendingPress && !c.Canceled)
            {
                _mouse.ButtonDown(MouseButton.Left, _downPos.X, _downPos.Y);
                _mouse.ButtonUp(MouseButton.Left, _downPos.X, _downPos.Y);
            }
            else if (_leftDown)
            {
                _mouse.ButtonUp(MouseButton.Left, _lastPos.X, _lastPos.Y);
            }
            _pendingPress = _leftDown = false;
            _primaryId = -1;
            _mode = _active.Count == 0 ? Mode.Idle : Mode.Drain;
            return;
        }
        if (_mode == Mode.Two && _active.Count < 2)
        {
            if (_scrolling) _mouse.Scroll(0, 0, ScrollPhase.Ended);
            _scrolling = false;
            _mode = _active.Count == 0 ? Mode.Idle : Mode.Drain;
        }
    }

    private void OnTwoFingerFrame()
    {
        var (centroid, dist) = CentroidAndDistance();
        double dx = centroid.X - _lastCentroid.X, dy = centroid.Y - _lastCentroid.Y;
        if (!_scrolling)
        {
            if (Dist(centroid, _twoStartCentroid) * Options.MmPerPx >= Options.ScrollStartMm)
            {
                _scrolling = true;
                _mouse.Scroll(centroid.X - _twoStartCentroid.X, centroid.Y - _twoStartCentroid.Y, ScrollPhase.Began);
                _lastCentroid = centroid;
            }
        }
        else if (dx != 0 || dy != 0)
        {
            _mouse.Scroll(dx, dy, ScrollPhase.Changed);
            _lastCentroid = centroid;
        }

        if (_baselineDist > 1)
        {
            double ratio = dist / _baselineDist;
            if (ratio >= 1 + Options.PinchThreshold)
            {
                _keyboard?.SendChord(new KeyChord(Options.ZoomModifier, Key.Equal));
                _baselineDist = dist;
            }
            else if (ratio <= 1 - Options.PinchThreshold)
            {
                _keyboard?.SendChord(new KeyChord(Options.ZoomModifier, Key.Minus));
                _baselineDist = dist;
            }
        }
    }

    private ((double X, double Y) Centroid, double Dist) CentroidAndDistance()
    {
        var pts = _active.OrderBy(kv => kv.Key).Take(2).Select(kv => kv.Value).ToArray();
        if (pts.Length < 2) return (pts.Length == 1 ? pts[0] : (0, 0), 0);
        return (((pts[0].X + pts[1].X) / 2, (pts[0].Y + pts[1].Y) / 2), Dist(pts[0], pts[1]));
    }

    private static double Dist((double X, double Y) a, (double X, double Y) b)
        => Math.Sqrt((a.X - b.X) * (a.X - b.X) + (a.Y - b.Y) * (a.Y - b.Y));

    /// <inheritdoc />
    public void Dispose()
    {
        try
        {
            if (_leftDown) _mouse.ButtonUp(MouseButton.Left, _lastPos.X, _lastPos.Y);
            if (_scrolling) _mouse.Scroll(0, 0, ScrollPhase.Ended);
        }
        catch (Exception ex) { Log.Warning(ex, "Mouse emulator cleanup failed"); }
        _mouse.Dispose();
        _keyboard?.Dispose();
    }
}
