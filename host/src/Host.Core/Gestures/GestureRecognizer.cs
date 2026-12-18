using Serilog;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Touch;

namespace TVTouch.Host.Core.Gestures;

/// <summary>Ngưỡng nhận dạng cử chỉ (mm trên màn, spec 2 "mọi ngưỡng tính bằng mm").</summary>
public sealed class GestureRecognizerOptions
{
    /// <summary>Thời gian giữ ngón thứ 2/3 để quyết định (ms).</summary>
    public int DecisionWindowMs { get; set; } = 80;
    /// <summary>Quãng vuốt tối thiểu (mm).</summary>
    public double SwipeMinMm { get; set; } = 60;
    /// <summary>Thời gian vuốt tối đa (ms).</summary>
    public int SwipeMaxMs { get; set; } = 600;
    /// <summary>Thời gian chạm 2 ngón tối đa (ms).</summary>
    public int TapMaxMs { get; set; } = 250;
    /// <summary>Di chuyển tối đa khi chạm (mm).</summary>
    public double TapMaxMoveMm { get; set; } = 8;
}

/// <summary>Cử chỉ đã nhận dạng; toạ độ là trọng tâm (px desktop ảo).</summary>
public readonly record struct RecognizedGesture(GestureKind Kind, double Px, double Py, int Fingers);

/// <summary>Đầu ra của bộ nhận dạng: các lô sự kiện chuyển cho HĐH (theo thứ tự) và cử chỉ đã nhận.</summary>
public sealed class GestureResult
{
    /// <summary>Các lô; mỗi lô là một lời gọi tạo sự kiện.</summary>
    public List<IReadOnlyList<TouchFrame>> Batches { get; } = new();
    /// <summary>Cử chỉ.</summary>
    public List<RecognizedGesture> Gestures { get; } = new();
}

/// <summary>
/// Nhận dạng cử chỉ tuỳ biến từ dòng điểm chạm (spec 6.6) và nuốt các điểm thuộc cử chỉ để không gửi trùng sang HĐH.
/// Thiết kế:
/// <list type="bullet">
/// <item>Ngón đầu tiên đi thẳng (không thêm trễ).</item>
/// <item>Khi ngón thứ 2/3 chạm và có cử chỉ nhiều ngón khả dĩ, giữ lại các ngón mới tối đa
/// <see cref="GestureRecognizerOptions.DecisionWindowMs"/> (chạm 2 ngón ở chế độ Chuột: tới <see cref="GestureRecognizerOptions.TapMaxMs"/>).</item>
/// <item>Đủ ≥ 3 ngón (và có cử chỉ 3/4 ngón) ⇒ vào chế độ nuốt: ngón đã gửi bị huỷ (Up + Canceled), mọi ngón bị nuốt tới khi nhấc hết.
/// Trung bình dịch chuyển ≥ 60 mm trong 600 ms ⇒ cử chỉ vuốt.</item>
/// <item>Hết thời gian quyết định mà không phải cử chỉ ⇒ xả: gửi Down của ngón bị giữ (và Up nếu đã nhấc).</item>
/// </list>
/// Không an toàn đa luồng.
/// </summary>
public sealed class GestureRecognizer
{
    private static readonly ILogger Log = Serilog.Log.ForContext<GestureRecognizer>();

    private enum Mode { Idle, Passthrough, Deciding, Swallow }
    private enum TrackState { Delivered, Held, Swallowed }

    private sealed class Track
    {
        public required TouchFrame Last;
        public double StartPx, StartPy;
        public long StartUs;
        public TrackState State;
        public bool Lifted;
    }

    private readonly Dictionary<byte, Track> _tracks = new();
    private Mode _mode = Mode.Idle;
    private long _deadlineUs;
    private long _gestureStartUs;
    private bool _recognized;
    private int _maxFingers;

    /// <summary>Tạo bộ nhận dạng.</summary>
    public GestureRecognizer(GestureMap map, GestureRecognizerOptions? options = null)
    {
        Map = map;
        Options = options ?? new GestureRecognizerOptions();
    }

    /// <summary>Ngưỡng.</summary>
    public GestureRecognizerOptions Options { get; }
    /// <summary>Bảng cử chỉ.</summary>
    public GestureMap Map { get; set; }
    /// <summary>Chế độ nhập (2 ngón chạm chỉ ở chế độ Chuột).</summary>
    public InputMode InputMode { get; set; } = InputMode.Touch;
    /// <summary>Đang vẽ chú thích: 3 ngón vuốt ngang luôn được nhận (để xoá).</summary>
    public bool AnnotationMode { get; set; }
    /// <summary>mm mỗi px của màn đích.</summary>
    public double MmPerPx { get; set; } = 0.5;
    /// <summary>Đang nuốt điểm (để chẩn đoán).</summary>
    public bool IsSwallowing => _mode == Mode.Swallow;

    /// <summary>Đặt lại (khi nhả hết / đổi chế độ).</summary>
    public void Reset()
    {
        _tracks.Clear();
        _mode = Mode.Idle;
        _maxFingers = 0;
        _recognized = false;
    }

    /// <summary>Xử lý lô sự kiện của một gói.</summary>
    public GestureResult Process(IReadOnlyList<TouchFrame> frames, long nowUs)
    {
        var result = new GestureResult();
        var batch = new List<TouchFrame>(frames.Count);
        foreach (var frame in frames)
        {
            var f = frame;
            if (f.Phase == TouchPhase.Hover)
            {
                if (_mode != Mode.Swallow) batch.Add(f);
                continue;
            }
            _tracks.TryGetValue(f.Id, out var t);
            if (f.Phase == TouchPhase.Update && t is null) f = f with { Phase = TouchPhase.Down };
            switch (f.Phase)
            {
                case TouchPhase.Down when t is null:
                    OnDown(f, nowUs, batch);
                    break;
                case TouchPhase.Down:
                case TouchPhase.Update:
                    t!.Last = f with { Phase = TouchPhase.Update };
                    if (t.State == TrackState.Delivered && !t.Lifted) batch.Add(t.Last);
                    break;
                case TouchPhase.Up:
                    if (t is null) break;
                    t.Last = f;
                    if (_mode == Mode.Deciding)
                    {
                        t.Lifted = true; // giữ Up tới khi quyết định
                    }
                    else
                    {
                        if (t.State == TrackState.Delivered) batch.Add(f);
                        _tracks.Remove(f.Id);
                    }
                    break;
            }
        }
        if (batch.Count > 0) result.Batches.Add(batch);
        Evaluate(nowUs, result);
        return result;
    }

    /// <summary>Gọi định kỳ để xử lý hết hạn quyết định.</summary>
    public GestureResult Tick(long nowUs)
    {
        var result = new GestureResult();
        Evaluate(nowUs, result);
        return result;
    }

    /// <summary>Thời điểm cần <see cref="Tick"/> tiếp theo.</summary>
    public long? NextDeadlineUs() => _mode == Mode.Deciding ? _deadlineUs : null;

    private int ActiveCount => _tracks.Values.Count(t => !t.Lifted);

    private bool SwipeCandidate() => AnnotationMode || Map.Has(k => GestureMap.FingerCount(k) >= 3);

    private bool TapCandidate() => InputMode == InputMode.Mouse && Map.Has(k => k == GestureKind.TwoFingerTap);

    private bool ShouldHold(int active) => active switch
    {
        <= 1 => false,
        2 => TapCandidate() || SwipeCandidate(),
        _ => SwipeCandidate(),
    };

    private void OnDown(TouchFrame f, long nowUs, List<TouchFrame> batch)
    {
        var t = new Track { Last = f, StartPx = f.Px, StartPy = f.Py, StartUs = nowUs };
        _tracks[f.Id] = t;
        int active = ActiveCount;
        if (_mode == Mode.Swallow)
        {
            t.State = TrackState.Swallowed;
            _maxFingers = Math.Max(_maxFingers, active);
            return;
        }
        if (active == 1 && _mode is Mode.Idle or Mode.Passthrough)
        {
            t.State = TrackState.Delivered;
            batch.Add(f);
            _mode = Mode.Passthrough;
            _maxFingers = 1;
            return;
        }
        if (ShouldHold(active))
        {
            t.State = TrackState.Held;
            if (_mode != Mode.Deciding) _maxFingers = active;
            _maxFingers = Math.Max(_maxFingers, active);
            _mode = Mode.Deciding;
            _deadlineUs = nowUs + Options.DecisionWindowMs * 1000L;
            if (TapCandidate() && active == 2)
                _deadlineUs = Math.Max(_deadlineUs, MinStartUs() + Options.TapMaxMs * 1000L);
            return;
        }
        t.State = TrackState.Delivered;
        batch.Add(f);
        _maxFingers = Math.Max(_maxFingers, active);
    }

    private long MinStartUs() => _tracks.Values.Count == 0 ? 0 : _tracks.Values.Min(t => t.StartUs);

    private void Evaluate(long nowUs, GestureResult result)
    {
        switch (_mode)
        {
            case Mode.Deciding:
                EvaluateDeciding(nowUs, result);
                if (_mode == Mode.Swallow) EvaluateSwallow(nowUs, result);
                break;
            case Mode.Swallow:
                EvaluateSwallow(nowUs, result);
                break;
            case Mode.Passthrough:
                if (_tracks.Count == 0) { _mode = Mode.Idle; _maxFingers = 0; }
                break;
        }
    }

    private void EvaluateDeciding(long nowUs, GestureResult result)
    {
        int active = ActiveCount;
        if (active >= 3 && SwipeCandidate())
        {
            EnterSwallow(nowUs, result);
            return;
        }
        if (TapCandidate() && _maxFingers == 2)
        {
            long elapsedMs = (nowUs - MinStartUs()) / 1000;
            double movedMm = _tracks.Values.Max(t => Dist(t.StartPx, t.StartPy, t.Last.Px, t.Last.Py)) * MmPerPx;
            if (movedMm > Options.TapMaxMoveMm || elapsedMs > Options.TapMaxMs)
            {
                Flush(result);
            }
            else if (active == 0)
            {
                var (cx, cy) = Centroid(_tracks.Values);
                var cancels = _tracks.Values.Where(t => t.State == TrackState.Delivered)
                    .Select(t => t.Last with { Phase = TouchPhase.Up, Canceled = true }).ToList();
                if (cancels.Count > 0) result.Batches.Add(cancels);
                result.Gestures.Add(new RecognizedGesture(GestureKind.TwoFingerTap, cx, cy, 2));
                Log.Information("Gesture recognized: {Gesture}", GestureKind.TwoFingerTap);
                _tracks.Clear();
                _mode = Mode.Idle;
                _maxFingers = 0;
            }
            return;
        }
        if (nowUs >= _deadlineUs || active == 0) Flush(result);
    }

    private void Flush(GestureResult result)
    {
        var downs = new List<TouchFrame>();
        foreach (var t in _tracks.Values.Where(t => t.State == TrackState.Held).OrderBy(t => t.Last.Id))
        {
            downs.Add(t.Last with { Phase = TouchPhase.Down, Synthetic = false });
            t.State = TrackState.Delivered;
        }
        if (downs.Count > 0) result.Batches.Add(downs);
        var ups = _tracks.Values.Where(t => t.Lifted).OrderBy(t => t.Last.Id)
            .Select(t => t.Last with { Phase = TouchPhase.Up }).ToList();
        foreach (var u in ups) _tracks.Remove(u.Id);
        if (ups.Count > 0) result.Batches.Add(ups);
        _mode = _tracks.Count > 0 ? Mode.Passthrough : Mode.Idle;
        if (_mode == Mode.Idle) _maxFingers = 0;
    }

    private void EnterSwallow(long nowUs, GestureResult result)
    {
        var cancels = _tracks.Values.Where(t => t.State == TrackState.Delivered).OrderBy(t => t.Last.Id)
            .Select(t => t.Last with { Phase = TouchPhase.Up, Canceled = true }).ToList();
        if (cancels.Count > 0) result.Batches.Add(cancels);
        foreach (var id in _tracks.Where(kv => kv.Value.Lifted).Select(kv => kv.Key).ToList()) _tracks.Remove(id);
        foreach (var t in _tracks.Values)
        {
            t.State = TrackState.Swallowed;
            t.StartPx = t.Last.Px;
            t.StartPy = t.Last.Py;
        }
        _maxFingers = Math.Max(_maxFingers, ActiveCount);
        _gestureStartUs = nowUs;
        _recognized = false;
        _mode = Mode.Swallow;
        Log.Debug("Multi-finger gesture candidate: swallowing {Count} contact(s), cancelled {Cancelled}", _tracks.Count, cancels.Count);
    }

    private void EvaluateSwallow(long nowUs, GestureResult result)
    {
        var active = _tracks.Values.Where(t => !t.Lifted).ToList();
        if (!_recognized && active.Count > 0 && nowUs - _gestureStartUs <= Options.SwipeMaxMs * 1000L)
        {
            double dx = active.Average(t => t.Last.Px - t.StartPx);
            double dy = active.Average(t => t.Last.Py - t.StartPy);
            double mm = Math.Sqrt(dx * dx + dy * dy) * MmPerPx;
            if (mm >= Options.SwipeMinMm)
            {
                int fingers = _maxFingers >= 4 ? 4 : 3;
                var kind = Classify(fingers, dx, dy);
                var (cx, cy) = Centroid(active);
                result.Gestures.Add(new RecognizedGesture(kind, cx, cy, fingers));
                _recognized = true;
                Log.Information("Gesture recognized: {Gesture} ({Mm:0} mm)", kind, mm);
            }
        }
        if (active.Count == 0)
        {
            _tracks.Clear();
            _mode = Mode.Idle;
            _maxFingers = 0;
        }
    }

    private static GestureKind Classify(int fingers, double dx, double dy)
    {
        bool horizontal = Math.Abs(dx) > Math.Abs(dy);
        if (fingers >= 4)
            return horizontal ? (dx < 0 ? GestureKind.FourFingerSwipeLeft : GestureKind.FourFingerSwipeRight)
                              : (dy < 0 ? GestureKind.FourFingerSwipeUp : GestureKind.FourFingerSwipeDown);
        return horizontal ? (dx < 0 ? GestureKind.ThreeFingerSwipeLeft : GestureKind.ThreeFingerSwipeRight)
                          : (dy < 0 ? GestureKind.ThreeFingerSwipeUp : GestureKind.ThreeFingerSwipeDown);
    }

    private static (double, double) Centroid(IEnumerable<Track> tracks)
    {
        var list = tracks.ToList();
        return list.Count == 0 ? (0, 0) : (list.Average(t => t.Last.Px), list.Average(t => t.Last.Py));
    }

    private static double Dist(double x0, double y0, double x1, double y1)
        => Math.Sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
}
