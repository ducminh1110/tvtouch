using Serilog;
using TVTouch.Host.Core.Diagnostics;
using TVTouch.Host.Core.Gestures;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Touch;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Core.Injection;

/// <summary>
/// Thành phần lớp phủ có thể "nhận" một điểm chạm (nút bàn phím ảo, trình mở app, vẽ chú thích, bài kiểm tra độ chính xác),
/// khi đó điểm đó không được gửi sang HĐH.
/// </summary>
public interface ITouchInterceptor
{
    /// <summary>Đang hoạt động.</summary>
    bool IsActive { get; }
    /// <summary>Có nhận điểm vừa chạm xuống không.</summary>
    bool TryClaim(in TouchFrame down);
    /// <summary>Nhận mọi sự kiện của điểm đã nhận (kể cả Down đầu tiên).</summary>
    void OnFrame(in TouchFrame frame);
}

/// <summary>
/// Đường ống nhập: <see cref="TouchTable"/> → <see cref="GestureRecognizer"/> → bộ chặn lớp phủ → <see cref="ITouchInjector"/>.
/// Bắt mọi lỗi tạo sự kiện (log và tiếp tục, spec 7.2), tính độ trễ theo protocol.md §4:
/// <c>latencyUs = injectTimeHost − (captureTimeUs − offset(S−H))</c>. An toàn đa luồng (khoá nội bộ).
/// </summary>
public sealed class InputPipeline : IDisposable
{
    private static readonly ILogger Log = Serilog.Log.ForContext<InputPipeline>();

    private readonly object _lock = new();
    private readonly TouchTable _table;
    private readonly GestureRecognizer _recognizer;
    private readonly IClock _clock;
    private readonly Dictionary<byte, ITouchInterceptor> _claims = new();
    private readonly SemaphoreSlim _signal = new(0, 1);
    private ITouchInjector _injector;
    private ITouchInterceptor[] _interceptors = [];
    private object? _owner;
    private bool _enabled = true;
    private long _injectErrors;

    /// <summary>Tạo đường ống.</summary>
    public InputPipeline(TouchTable table, GestureRecognizer recognizer, ITouchInjector injector, IClock clock, GestureActionExecutor? executor = null)
    {
        _table = table;
        _recognizer = recognizer;
        _injector = injector;
        _clock = clock;
        Executor = executor;
    }

    /// <summary>Bộ thực thi hành động cử chỉ.</summary>
    public GestureActionExecutor? Executor { get; set; }
    /// <summary>Bảng điểm.</summary>
    public TouchTable Table => _table;
    /// <summary>Bộ nhận dạng.</summary>
    public GestureRecognizer Recognizer => _recognizer;
    /// <summary>Bộ tạo sự kiện hiện tại.</summary>
    public ITouchInjector Injector { get { lock (_lock) return _injector; } }
    /// <summary>Lơ lửng di chuyển con trỏ.</summary>
    public bool HoverMovesCursor { get; set; }
    /// <summary>Thống kê độ trễ.</summary>
    public LatencyStats Latency { get; } = new();
    /// <summary>Tần số gói chạm hợp lệ.</summary>
    public RateCounter PacketRate { get; } = new();
    /// <summary>Số lỗi tạo sự kiện.</summary>
    public long InjectErrors => Interlocked.Read(ref _injectErrors);
    /// <summary>Số gói bị bỏ vì một Sensor khác đang điều khiển.</summary>
    public long ForeignPacketsDropped { get; private set; }
    /// <summary>Bộ ghi phiên (null = tắt).</summary>
    public SessionRecorder? Recorder { get; set; }

    /// <summary>Sự kiện thô (sau ánh xạ) — vòng tròn điểm chạm trên lớp phủ.</summary>
    public event Action<IReadOnlyList<TouchFrame>>? FramesObserved;
    /// <summary>Cử chỉ được nhận.</summary>
    public event Action<RecognizedGesture>? GestureRecognized;

    /// <summary>Bật/tắt nhận chạm. Tắt ⇒ nhả hết ngay.</summary>
    public bool Enabled
    {
        get => _enabled;
        set
        {
            if (_enabled == value) return;
            if (!value) ReleaseAll("touch disabled");
            _enabled = value;
            Log.Information("Touch input {State}", value ? "enabled" : "disabled");
        }
    }

    /// <summary>Đổi màn đích.</summary>
    public void SetMapper(CoordinateMapper mapper)
    {
        lock (_lock)
        {
            DeliverLocked(_recognizer.Process(_table.ReleaseAll("display changed"), _clock.NowUs), null, null);
            _recognizer.Reset();
            _table.Mapper = mapper;
            _recognizer.MmPerPx = mapper.MmPerPx;
        }
    }

    /// <summary>Đổi bộ tạo sự kiện (đổi chế độ nhập). Nhả hết trên bộ cũ trước; trả bộ cũ để người gọi Dispose.</summary>
    public ITouchInjector SwapInjector(ITouchInjector injector)
    {
        lock (_lock)
        {
            DeliverLocked(_recognizer.Process(_table.ReleaseAll("injector swap"), _clock.NowUs), null, null);
            _recognizer.Reset();
            _claims.Clear();
            var old = _injector;
            _injector = injector;
            return old;
        }
    }

    /// <summary>Thêm bộ chặn.</summary>
    public void AddInterceptor(ITouchInterceptor interceptor)
    {
        lock (_lock) _interceptors = [.. _interceptors, interceptor];
    }

    /// <summary>Đặt timeout/chu kỳ từ TouchConfig.</summary>
    public void ApplyTimings(int releaseTimeoutMs, int reupdateMs)
    {
        lock (_lock)
        {
            _table.ReleaseTimeoutMs = releaseTimeoutMs;
            _table.ReupdateMs = reupdateMs;
        }
    }

    /// <summary>Nhận một gói hợp lệ từ <paramref name="source"/> (một phiên Sensor).</summary>
    /// <param name="packet">Gói.</param>
    /// <param name="source">Phiên gửi.</param>
    /// <param name="offsetSensorMinusHostUs">offset(S−H) từ đồng bộ đồng hồ, null nếu chưa có.</param>
    public void OnPacket(UdpTouchPacket packet, object source, double? offsetSensorMinusHostUs)
    {
        long now = _clock.NowUs;
        PacketRate.Mark(now);
        Recorder?.Record(packet, now);
        lock (_lock)
        {
            if (_owner is not null && !ReferenceEquals(_owner, source) && _table.HasActivity)
            {
                ForeignPacketsDropped++;
                return;
            }
            _owner = source;
            var frames = _table.Process(packet, now);
            if (frames.Count > 0) RaiseObserved(frames);
            if (!_enabled) return;
            DeliverLocked(_recognizer.Process(frames, now), packet, offsetSensorMinusHostUs);
        }
        if (_signal.CurrentCount == 0) { try { _signal.Release(); } catch (SemaphoreFullException) { } }
    }

    /// <summary>Gọi định kỳ: tự nhả 250 ms, phát lại UPDATE, hết hạn quyết định cử chỉ.</summary>
    public void Tick()
    {
        long now = _clock.NowUs;
        lock (_lock)
        {
            var frames = _table.Tick(now);
            if (frames.Count > 0) RaiseObserved(frames);
            if (!_enabled) return;
            var r = frames.Count > 0 ? _recognizer.Process(frames, now) : _recognizer.Tick(now);
            if (frames.Count > 0)
            {
                var extra = _recognizer.Tick(now);
                r.Batches.AddRange(extra.Batches);
                r.Gestures.AddRange(extra.Gestures);
            }
            DeliverLocked(r, null, null);
        }
    }

    /// <summary>Nhả hết điểm (mất kết nối, tắt...).</summary>
    public void ReleaseAll(string reason)
    {
        lock (_lock)
        {
            var frames = _table.ReleaseAll(reason);
            if (frames.Count > 0) RaiseObserved(frames);
            DeliverLocked(_recognizer.Process(frames, _clock.NowUs), null, null);
            _recognizer.Reset();
            _owner = null;
        }
    }

    /// <summary>Phiên <paramref name="source"/> đóng: nếu nó đang điều khiển thì nhả hết.</summary>
    public void ReleaseSource(object source, string reason)
    {
        bool mine;
        lock (_lock) mine = ReferenceEquals(_owner, source);
        if (mine) ReleaseAll(reason);
    }

    /// <summary>Vòng lặp nền gọi <see cref="Tick"/> theo hạn kế tiếp (ngủ khi không có điểm).</summary>
    public async Task RunAsync(CancellationToken ct)
    {
        Log.Information("Input pipeline tick loop started");
        while (!ct.IsCancellationRequested)
        {
            try
            {
                long? deadline;
                lock (_lock)
                {
                    var a = _table.NextDeadlineUs();
                    var b = _recognizer.NextDeadlineUs();
                    deadline = a is null ? b : b is null ? a : Math.Min(a.Value, b.Value);
                }
                if (deadline is null)
                {
                    await _signal.WaitAsync(TimeSpan.FromMilliseconds(500), ct).ConfigureAwait(false);
                    continue;
                }
                long waitUs = deadline.Value - _clock.NowUs;
                if (waitUs > 500) await Task.Delay(TimeSpan.FromMilliseconds(Math.Min(20, Math.Max(1, waitUs / 1000.0))), ct).ConfigureAwait(false);
                Tick();
            }
            catch (OperationCanceledException) { break; }
            catch (Exception ex)
            {
                Log.Error(ex, "Tick loop error");
            }
        }
    }

    private void RaiseObserved(IReadOnlyList<TouchFrame> frames)
    {
        try { FramesObserved?.Invoke(frames); }
        catch (Exception ex) { Log.Warning(ex, "FramesObserved handler failed"); }
    }

    private void DeliverLocked(GestureResult result, UdpTouchPacket? packet, double? offsetUs)
    {
        foreach (var batch in result.Batches)
        {
            var contacts = new List<TouchContact>(batch.Count);
            TouchFrame? hover = null;
            bool real = false;
            foreach (var f in batch)
            {
                if (f.Phase == TouchPhase.Hover) { hover = f; continue; }
                if (RouteToInterceptor(f)) continue;
                contacts.Add(new TouchContact(f.Id, f.Phase switch
                {
                    TouchPhase.Down => ContactPhase.Down,
                    TouchPhase.Up => ContactPhase.Up,
                    _ => ContactPhase.Update,
                }, f.Px, f.Py, f.SizePx, f.Canceled));
                real |= !f.Synthetic;
            }
            if (contacts.Count > 0)
            {
                try
                {
                    _injector.Inject(contacts);
                }
                catch (Exception ex)
                {
                    long n = Interlocked.Increment(ref _injectErrors);
                    if (n == 1 || n % 100 == 0) Log.Error(ex, "Injector {Injector} failed ({Count} errors so far)", _injector.Name, n);
                }
                if (real && packet is not null && offsetUs is { } off)
                {
                    long injectTime = _clock.NowUs;
                    double latencyUs = injectTime - (packet.CaptureTimeUs - off);
                    Latency.Add(latencyUs / 1000.0);
                }
            }
            else if (hover is { } h && HoverMovesCursor && _table.HeldCount == 0)
            {
                try { _injector.MoveCursor(h.Px, h.Py); }
                catch (Exception ex) { Log.Debug(ex, "MoveCursor failed"); }
            }
        }

        foreach (var g in result.Gestures)
        {
            try { GestureRecognized?.Invoke(g); }
            catch (Exception ex) { Log.Warning(ex, "GestureRecognized handler failed"); }
            var action = _recognizer.AnnotationMode && g.Kind is GestureKind.ThreeFingerSwipeLeft or GestureKind.ThreeFingerSwipeRight
                ? GestureAction.Of(BuiltInAction.ClearAnnotations)
                : _recognizer.Map.Find(g.Kind);
            if (action is not null && Executor is { } exec)
                _ = Task.Run(() => exec.Execute(action, g));
        }
    }

    private bool RouteToInterceptor(in TouchFrame f)
    {
        if (_claims.TryGetValue(f.Id, out var ic))
        {
            try { ic.OnFrame(f); } catch (Exception ex) { Log.Warning(ex, "Interceptor failed"); }
            if (f.Phase == TouchPhase.Up) _claims.Remove(f.Id);
            return true;
        }
        if (f.Phase != TouchPhase.Down) return false;
        foreach (var candidate in _interceptors)
        {
            try
            {
                if (candidate.IsActive && candidate.TryClaim(f))
                {
                    _claims[f.Id] = candidate;
                    candidate.OnFrame(f);
                    return true;
                }
            }
            catch (Exception ex) { Log.Warning(ex, "Interceptor failed"); }
        }
        return false;
    }

    /// <inheritdoc />
    public void Dispose() => _signal.Dispose();
}
