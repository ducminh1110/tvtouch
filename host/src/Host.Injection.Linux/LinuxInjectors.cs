using Serilog;
using TVTouch.Host.Core.Injection;
using static TVTouch.Host.Injection.Linux.EvCodes;

namespace TVTouch.Host.Injection.Linux;

/// <summary>Vùng desktop ảo (px) mà thiết bị uinput phủ lên; App cập nhật từ danh sách màn.</summary>
public static class LinuxDesktop
{
    /// <summary>(X, Y, W, H) desktop ảo; null = suy từ màn đích (0,0 → mép phải dưới của màn).</summary>
    public static (int X, int Y, int W, int H)? Bounds { get; set; }

    internal static (int X, int Y, int W, int H) Resolve(InjectorContext? ctx)
    {
        if (Bounds is { } b && b.W > 0 && b.H > 0) return b;
        if (ctx is null) return (0, 0, 1920, 1080);
        var d = ctx.Display;
        int x = Math.Min(0, d.X), y = Math.Min(0, d.Y);
        return (x, y, Math.Max(d.X + d.WidthPx, d.WidthPx) - x, Math.Max(d.Y + d.HeightPx, d.HeightPx) - y);
    }
}

/// <summary>
/// Màn cảm ứng ảo qua /dev/uinput (INPUT_PROP_DIRECT, MT type B). Trên X11, thiết bị cảm ứng trực tiếp được ánh xạ
/// lên toàn bộ root window ⇒ phạm vi ABS = desktop ảo. Trên Wayland, compositor có thể ánh xạ vào một màn —
/// xem README (giới hạn).
/// </summary>
public sealed class LinuxTouchInjector : ITouchInjector
{
    private readonly UinputTouchEncoder _encoder = new();
    private UinputDevice? _device;
    private LinuxPointer? _pointer;
    private InjectorContext? _context;
    private (int X, int Y, int W, int H) _bounds;
    private readonly object _lock = new();

    /// <inheritdoc />
    public string Name => "linux-uinput-touch";
    /// <inheritdoc />
    public InjectorCapabilities Capabilities => InjectorCapabilities.MultiTouch | InjectorCapabilities.HoverCursor;

    /// <summary>Đặc tả thiết bị chạm cho vùng cho trước (thuần tuý, kiểm thử được).</summary>
    public static UinputDeviceSpec BuildSpec(int width, int height, double mmPerPx)
    {
        int res = mmPerPx > 0 ? Math.Max(1, (int)Math.Round(1.0 / mmPerPx)) : 4; // đơn vị/mm
        var spec = new UinputDeviceSpec { Name = "TVTouch Virtual Touchscreen", Product = 1 };
        spec.EvBits.AddRange([EV_SYN, EV_KEY, EV_ABS]);
        spec.KeyBits.AddRange([BTN_TOUCH, BTN_TOOL_FINGER]);
        spec.Props.Add(INPUT_PROP_DIRECT);
        spec.Axes.Add(new(ABS_X, 0, width - 1, res));
        spec.Axes.Add(new(ABS_Y, 0, height - 1, res));
        spec.Axes.Add(new(ABS_MT_SLOT, 0, UinputTouchEncoder.Slots - 1));
        spec.Axes.Add(new(ABS_MT_TRACKING_ID, 0, 0xFFFF));
        spec.Axes.Add(new(ABS_MT_POSITION_X, 0, width - 1, res));
        spec.Axes.Add(new(ABS_MT_POSITION_Y, 0, height - 1, res));
        spec.Axes.Add(new(ABS_MT_TOUCH_MAJOR, 0, Math.Max(width, height)));
        spec.Axes.Add(new(ABS_MT_PRESSURE, 0, 255));
        return spec;
    }

    /// <inheritdoc />
    public bool Initialize(InjectorContext context)
    {
        lock (_lock)
        {
            _context = context;
            return Create();
        }
    }

    private bool Create()
    {
        _device?.Dispose();
        _bounds = LinuxDesktop.Resolve(_context);
        _encoder.Origin = (_bounds.X, _bounds.Y);
        _encoder.Size = (_bounds.W, _bounds.H);
        _encoder.Reset();
        _device = UinputDevice.Create(BuildSpec(_bounds.W, _bounds.H, _context?.MmPerPx ?? 0.25));
        return _device is not null;
    }

    /// <inheritdoc />
    public void UpdateContext(InjectorContext context)
    {
        lock (_lock)
        {
            _context = context;
            _pointer?.UpdateContext(context);
            if (LinuxDesktop.Resolve(context) != _bounds && _device is not null)
            {
                Log.Information("Desktop size changed; recreating uinput touch device");
                Create();
            }
        }
    }

    /// <inheritdoc />
    public void Inject(IReadOnlyList<TouchContact> contacts)
    {
        lock (_lock)
        {
            if (_device is null) return;
            _device.Write(_encoder.Encode(contacts));
        }
    }

    /// <inheritdoc />
    public void MoveCursor(double x, double y)
    {
        lock (_lock)
        {
            if (_pointer is null && _context is not null)
            {
                _pointer = new LinuxPointer();
                if (!_pointer.Initialize(_context)) { _pointer.Dispose(); _pointer = null; return; }
            }
            _pointer?.MoveTo(x, y, false);
        }
    }

    /// <inheritdoc />
    public void Dispose()
    {
        lock (_lock)
        {
            if (_device is not null && _encoder.ActiveCount > 0)
            {
                var ups = Enumerable.Range(0, 256).Select(i => new TouchContact(i, ContactPhase.Up, 0, 0, 0)).ToList();
                _device.Write(_encoder.Encode(ups));
            }
            _device?.Dispose();
            _device = null;
            _pointer?.Dispose();
            _pointer = null;
        }
    }
}

/// <summary>
/// Chuột ảo tuyệt đối qua uinput (ABS_X/ABS_Y + BTN_LEFT/RIGHT + bánh xe độ phân giải cao 120/nấc).
/// Source: https://www.kernel.org/doc/html/latest/input/event-codes.html (REL_WHEEL_HI_RES)
/// </summary>
public sealed class LinuxPointer : IMouseOutput
{
    /// <summary>Px ngón cho một nấc bánh xe.</summary>
    public const double PixelsPerNotch = 60;
    private UinputDevice? _device;
    private (int X, int Y, int W, int H) _bounds;
    private InjectorContext? _context;
    private double _wheelAcc, _hwheelAcc, _wheelLoAcc, _hwheelLoAcc;

    /// <inheritdoc />
    public string Name => "linux-uinput-pointer";

    /// <summary>Đặc tả thiết bị.</summary>
    public static UinputDeviceSpec BuildSpec(int width, int height)
    {
        var spec = new UinputDeviceSpec { Name = "TVTouch Virtual Pointer", Product = 2 };
        spec.EvBits.AddRange([EV_SYN, EV_KEY, EV_REL, EV_ABS]);
        spec.KeyBits.AddRange([BTN_LEFT, BTN_RIGHT]);
        spec.RelBits.AddRange([REL_WHEEL, REL_HWHEEL, REL_WHEEL_HI_RES, REL_HWHEEL_HI_RES]);
        spec.Axes.Add(new(ABS_X, 0, width - 1));
        spec.Axes.Add(new(ABS_Y, 0, height - 1));
        return spec;
    }

    /// <inheritdoc />
    public bool Initialize(InjectorContext context)
    {
        _context = context;
        _bounds = LinuxDesktop.Resolve(context);
        _device = UinputDevice.Create(BuildSpec(_bounds.W, _bounds.H));
        return _device is not null;
    }

    /// <inheritdoc />
    public void UpdateContext(InjectorContext context)
    {
        _context = context;
        var b = LinuxDesktop.Resolve(context);
        if (b == _bounds || _device is null) return;
        _device.Dispose();
        _bounds = b;
        _device = UinputDevice.Create(BuildSpec(b.W, b.H));
    }

    private void Pos(List<InputEvent> ev, double x, double y)
    {
        ev.Add(new(EV_ABS, ABS_X, Math.Clamp((int)Math.Round(x) - _bounds.X, 0, _bounds.W - 1)));
        ev.Add(new(EV_ABS, ABS_Y, Math.Clamp((int)Math.Round(y) - _bounds.Y, 0, _bounds.H - 1)));
    }

    /// <inheritdoc />
    public void MoveTo(double x, double y, bool dragging)
    {
        var ev = new List<InputEvent>();
        Pos(ev, x, y);
        ev.Add(new(EV_SYN, SYN_REPORT, 0));
        _device?.Write(ev);
    }

    private void Button(MouseButton b, double x, double y, int value)
    {
        var ev = new List<InputEvent>();
        Pos(ev, x, y);
        ev.Add(new(EV_SYN, SYN_REPORT, 0));
        ev.Add(new(EV_KEY, b == MouseButton.Left ? BTN_LEFT : BTN_RIGHT, value));
        ev.Add(new(EV_SYN, SYN_REPORT, 0));
        _device?.Write(ev);
    }

    /// <inheritdoc />
    public void ButtonDown(MouseButton button, double x, double y) => Button(button, x, y, 1);

    /// <inheritdoc />
    public void ButtonUp(MouseButton button, double x, double y) => Button(button, x, y, 0);

    /// <inheritdoc />
    public void Scroll(double dxPx, double dyPx, ScrollPhase phase)
    {
        if (phase == ScrollPhase.Began) { _wheelAcc = _hwheelAcc = _wheelLoAcc = _hwheelLoAcc = 0; }
        _device?.Write(EncodeScroll(dxPx, dyPx, ref _wheelAcc, ref _hwheelAcc, ref _wheelLoAcc, ref _hwheelLoAcc));
    }

    /// <summary>
    /// Mã hoá cuộn: REL_WHEEL_HI_RES (120/nấc) và REL_WHEEL cổ điển khi đủ một nấc (kernel yêu cầu gửi cả hai).
    /// REL_WHEEL dương = cuộn lên (nội dung đi xuống, theo ngón đi xuống); REL_HWHEEL dương = cuộn sang phải.
    /// </summary>
    internal static List<InputEvent> EncodeScroll(double dxPx, double dyPx, ref double hiV, ref double hiH, ref double loV, ref double loH)
    {
        var ev = new List<InputEvent>();
        hiV += dyPx * 120 / PixelsPerNotch;
        hiH += -dxPx * 120 / PixelsPerNotch;
        int v = (int)Math.Truncate(hiV), h = (int)Math.Truncate(hiH);
        hiV -= v; hiH -= h;
        if (v != 0)
        {
            ev.Add(new(EV_REL, REL_WHEEL_HI_RES, v));
            loV += v;
            int notches = (int)Math.Truncate(loV / 120);
            if (notches != 0) { ev.Add(new(EV_REL, REL_WHEEL, notches)); loV -= notches * 120; }
        }
        if (h != 0)
        {
            ev.Add(new(EV_REL, REL_HWHEEL_HI_RES, h));
            loH += h;
            int notches = (int)Math.Truncate(loH / 120);
            if (notches != 0) { ev.Add(new(EV_REL, REL_HWHEEL, notches)); loH -= notches * 120; }
        }
        if (ev.Count > 0) ev.Add(new(EV_SYN, SYN_REPORT, 0));
        return ev;
    }

    /// <inheritdoc />
    public void Dispose() { _device?.Dispose(); _device = null; }
}

/// <summary>Bàn phím ảo uinput cho tổ hợp phím của cử chỉ.</summary>
public sealed class LinuxKeyboard : IKeyboardInjector
{
    private UinputDevice? _device;

    /// <inheritdoc />
    public string Name => "linux-uinput-keyboard";

    /// <summary>Đặc tả.</summary>
    public static UinputDeviceSpec BuildSpec()
    {
        var spec = new UinputDeviceSpec { Name = "TVTouch Virtual Keyboard", Product = 3 };
        spec.EvBits.AddRange([EV_SYN, EV_KEY]);
        foreach (Key k in Enum.GetValues<Key>()) if (KeyCode(k) is { } c) spec.KeyBits.Add(c);
        spec.KeyBits.AddRange([KEY_LEFTCTRL, KEY_LEFTALT, KEY_LEFTSHIFT, KEY_LEFTMETA]);
        return spec;
    }

    /// <inheritdoc />
    public bool Initialize()
    {
        _device = UinputDevice.Create(BuildSpec());
        return _device is not null;
    }

    /// <inheritdoc />
    public void SendChord(KeyChord chord) => _device?.Write(EncodeChord(chord));

    /// <summary>Dãy sự kiện cho tổ hợp.</summary>
    public static List<InputEvent> EncodeChord(KeyChord chord)
    {
        var mods = new List<ushort>();
        if (chord.Modifiers.HasFlag(KeyModifiers.Ctrl)) mods.Add(KEY_LEFTCTRL);
        if (chord.Modifiers.HasFlag(KeyModifiers.Alt)) mods.Add(KEY_LEFTALT);
        if (chord.Modifiers.HasFlag(KeyModifiers.Shift)) mods.Add(KEY_LEFTSHIFT);
        if (chord.Modifiers.HasFlag(KeyModifiers.Meta)) mods.Add(KEY_LEFTMETA);
        var ev = new List<InputEvent>();
        foreach (var m in mods) ev.Add(new(EV_KEY, m, 1));
        if (mods.Count > 0) ev.Add(new(EV_SYN, SYN_REPORT, 0));
        if (KeyCode(chord.Key) is { } k)
        {
            ev.Add(new(EV_KEY, k, 1));
            ev.Add(new(EV_SYN, SYN_REPORT, 0));
            ev.Add(new(EV_KEY, k, 0));
            ev.Add(new(EV_SYN, SYN_REPORT, 0));
        }
        for (int i = mods.Count - 1; i >= 0; i--) ev.Add(new(EV_KEY, mods[i], 0));
        if (mods.Count > 0) ev.Add(new(EV_SYN, SYN_REPORT, 0));
        return ev;
    }

    private static readonly ushort[] Letters =
    [
        KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I, KEY_J, KEY_K, KEY_L, KEY_M,
        KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R, KEY_S, KEY_T, KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z,
    ];

    /// <summary>Key → KEY_*.</summary>
    public static ushort? KeyCode(Key key) => key switch
    {
        >= Key.A and <= Key.Z => Letters[key - Key.A],
        Key.D0 => KEY_0,
        >= Key.D1 and <= Key.D9 => (ushort)(KEY_1 + (key - Key.D1)),
        >= Key.F1 and <= Key.F10 => (ushort)(KEY_F1 + (key - Key.F1)),
        Key.F11 => KEY_F11,
        Key.F12 => KEY_F12,
        Key.Tab => KEY_TAB,
        Key.Enter => KEY_ENTER,
        Key.Escape => KEY_ESC,
        Key.Space => KEY_SPACE,
        Key.Backspace => KEY_BACKSPACE,
        Key.Delete => KEY_DELETE,
        Key.Up => KEY_UP,
        Key.Down => KEY_DOWN,
        Key.Left => KEY_LEFT,
        Key.Right => KEY_RIGHT,
        Key.Home => KEY_HOME,
        Key.End => KEY_END,
        Key.PageUp => KEY_PAGEUP,
        Key.PageDown => KEY_PAGEDOWN,
        Key.Equal => KEY_EQUAL,
        Key.Minus => KEY_MINUS,
        _ => null,
    };

    /// <inheritdoc />
    public void Dispose() { _device?.Dispose(); _device = null; }
}
