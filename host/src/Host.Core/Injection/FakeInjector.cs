namespace TVTouch.Host.Core.Injection;

/// <summary>Một lời gọi đã ghi bởi <see cref="FakeInjector"/>/<see cref="FakeMouseOutput"/>.</summary>
public sealed record InjectorCall(string Kind, IReadOnlyList<TouchContact> Contacts, double X = 0, double Y = 0, string? Detail = null);

/// <summary>Bộ tạo sự kiện giả: ghi lại mọi lời gọi (test, chế độ không HĐH hỗ trợ).</summary>
public sealed class FakeInjector : ITouchInjector, IKeyboardInjector
{
    private readonly List<InjectorCall> _calls = new();
    private readonly object _lock = new();

    /// <summary>Ném ngoại lệ ở mỗi lời gọi Inject (để test pipeline bắt lỗi).</summary>
    public bool ThrowOnInject { get; set; }

    /// <inheritdoc />
    public string Name => "fake";
    /// <inheritdoc />
    public InjectorCapabilities Capabilities => InjectorCapabilities.MultiTouch | InjectorCapabilities.HoverCursor | InjectorCapabilities.Cancel;
    /// <summary>Đã khởi tạo.</summary>
    public bool Initialized { get; private set; }
    /// <summary>Ngữ cảnh gần nhất.</summary>
    public InjectorContext? Context { get; private set; }

    /// <summary>Sự kiện mỗi khi có lời gọi (để test chờ).</summary>
    public event Action<InjectorCall>? Called;

    /// <summary>Bản sao danh sách lời gọi.</summary>
    public IReadOnlyList<InjectorCall> Calls { get { lock (_lock) return _calls.ToArray(); } }

    /// <summary>Mọi điểm theo thứ tự đã gửi.</summary>
    public IReadOnlyList<TouchContact> AllContacts { get { lock (_lock) return _calls.Where(c => c.Kind == "inject").SelectMany(c => c.Contacts).ToArray(); } }

    /// <summary>Xoá lịch sử.</summary>
    public void Clear() { lock (_lock) _calls.Clear(); }

    /// <inheritdoc />
    public bool Initialize(InjectorContext context) { Initialized = true; Context = context; return true; }
    /// <inheritdoc />
    public bool Initialize() { Initialized = true; return true; }
    /// <inheritdoc />
    public void UpdateContext(InjectorContext context) { Context = context; Record(new InjectorCall("context", [])); }

    /// <inheritdoc />
    public void Inject(IReadOnlyList<TouchContact> contacts)
    {
        if (ThrowOnInject) throw new InvalidOperationException("Injected failure");
        Record(new InjectorCall("inject", contacts.ToArray()));
    }

    /// <inheritdoc />
    public void MoveCursor(double x, double y) => Record(new InjectorCall("cursor", [], x, y));

    /// <inheritdoc />
    public void SendChord(KeyChord chord) => Record(new InjectorCall("chord", [], Detail: chord.ToString()));

    private void Record(InjectorCall call)
    {
        lock (_lock) _calls.Add(call);
        Called?.Invoke(call);
    }

    /// <inheritdoc />
    public void Dispose() { }
}

/// <summary>Đầu ra chuột giả, ghi lại thao tác.</summary>
public sealed class FakeMouseOutput : IMouseOutput
{
    private readonly List<InjectorCall> _calls = new();

    /// <inheritdoc />
    public string Name => "fake-mouse";
    /// <summary>Lịch sử.</summary>
    public IReadOnlyList<InjectorCall> Calls => _calls;
    /// <summary>Chuỗi tóm tắt (vd. "move,down:Left,up:Left").</summary>
    public IEnumerable<string> Summary => _calls.Select(c => c.Detail is null ? c.Kind : c.Kind + ":" + c.Detail);

    /// <inheritdoc />
    public bool Initialize(InjectorContext context) => true;
    /// <inheritdoc />
    public void UpdateContext(InjectorContext context) { }
    /// <inheritdoc />
    public void MoveTo(double x, double y, bool dragging) => _calls.Add(new("move", [], x, y, dragging ? "drag" : null));
    /// <inheritdoc />
    public void ButtonDown(MouseButton button, double x, double y) => _calls.Add(new("down", [], x, y, button.ToString()));
    /// <inheritdoc />
    public void ButtonUp(MouseButton button, double x, double y) => _calls.Add(new("up", [], x, y, button.ToString()));
    /// <inheritdoc />
    public void Scroll(double dxPx, double dyPx, ScrollPhase phase) => _calls.Add(new("scroll", [], dxPx, dyPx, phase.ToString()));
    /// <inheritdoc />
    public void Dispose() { }
}

/// <summary>Bộ tạo sự kiện rỗng (khi nền tảng không hỗ trợ); chỉ ghi log một lần.</summary>
public sealed class NullInjector : ITouchInjector
{
    /// <inheritdoc />
    public string Name => "null";
    /// <inheritdoc />
    public InjectorCapabilities Capabilities => InjectorCapabilities.None;
    /// <inheritdoc />
    public bool Initialize(InjectorContext context) => true;
    /// <inheritdoc />
    public void UpdateContext(InjectorContext context) { }
    /// <inheritdoc />
    public void Inject(IReadOnlyList<TouchContact> contacts) { }
    /// <inheritdoc />
    public void MoveCursor(double x, double y) { }
    /// <inheritdoc />
    public void Dispose() { }
}
