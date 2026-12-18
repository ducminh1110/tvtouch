using Avalonia.Threading;
using Serilog;
using TVTouch.Host.Core.Diagnostics;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Touch;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Overlay;

/// <summary>
/// Điều khiển lớp phủ trên tivi (spec 6.5/6.6): mẫu hiệu chuẩn, vòng chạm, thông báo, nút bàn phím ảo, trình mở app,
/// vẽ chú thích, bài kiểm tra độ chính xác. An toàn gọi từ mọi luồng (chuyển sang luồng UI của Avalonia).
/// Các thành phần nhận chạm được cung cấp qua <see cref="Interceptors"/> để gắn vào <see cref="InputPipeline"/>.
/// </summary>
public sealed class OverlayController : IDisposable
{
    private readonly IClock _clock;
    private readonly OverlayModel _model = new();
    private OverlayWindow? _window;
    private OverlaySurface? _surface;
    private DispatcherTimer? _timer;
    private volatile DisplayInfo? _display;
    private volatile bool _sensorConnected;
    private bool _showKeyboardButton = true;
    private long _lastActivityUs;

    // Ảnh chụp cho luồng pipeline (TryClaim) — đọc không khoá, ghi trên UI.
    private volatile KeyboardHit? _kbHit;
    private volatile IReadOnlyList<LauncherTile>? _launcherHit;
    private volatile bool _annotating;
    private AccuracyTest? _accuracy;
    private readonly object _accLock = new();

    private sealed record KeyboardHit(double X, double Y, double R);

    /// <summary>Tạo.</summary>
    public OverlayController(IClock? clock = null)
    {
        _clock = clock ?? SystemClock.Instance;
        Interceptors = [new KeyboardButtonInterceptor(this), new LauncherInterceptor(this), new AccuracyInterceptor(this), new AnnotationInterceptor(this)];
    }

    /// <summary>Các bộ chặn để gắn vào đường ống (theo thứ tự ưu tiên).</summary>
    public IReadOnlyList<ITouchInterceptor> Interceptors { get; }

    /// <summary>Nút bàn phím ảo được chạm.</summary>
    public event Action? KeyboardButtonPressed;
    /// <summary>Chọn một ô trình mở app.</summary>
    public event Action<LauncherItem>? LauncherItemChosen;
    /// <summary>Bài kiểm tra độ chính xác xong.</summary>
    public event Action<AccuracyResult>? AccuracyCompleted;

    /// <summary>mm/px của màn (bài kiểm tra độ chính xác).</summary>
    public double MmPerPx { get; set; } = 0.25;

    /// <summary>Màn đang phủ.</summary>
    public DisplayInfo? Display => _display;

    /// <summary>Đặt màn tivi (null = ẩn lớp phủ).</summary>
    public void SetDisplay(DisplayInfo? display)
    {
        _display = display;
        Ui(() =>
        {
            if (display is not null) { _model.WidthPx = display.WidthPx; _model.HeightPx = display.HeightPx; }
            _window?.FitTo(display);
            UpdateKeyboardButton();
            Refresh();
        });
    }

    /// <summary>Hiện vòng tròn điểm chạm.</summary>
    public bool ShowTouchRings
    {
        get => _model.ShowRings;
        set => Ui(() => { _model.ShowRings = value; Refresh(); });
    }

    /// <summary>Hiện nút bàn phím ảo nổi (khi có iPhone kết nối).</summary>
    public bool ShowKeyboardButton
    {
        get => _showKeyboardButton;
        set { _showKeyboardButton = value; Ui(() => { UpdateKeyboardButton(); Refresh(); }); }
    }

    /// <summary>Có Sensor đang kết nối.</summary>
    public bool SensorConnected
    {
        get => _sensorConnected;
        set { _sensorConnected = value; Ui(() => { UpdateKeyboardButton(); Refresh(); }); }
    }

    private void UpdateKeyboardButton()
    {
        if (_showKeyboardButton && _sensorConnected && _display is not null && _model.Calibration is null)
        {
            double r = Math.Max(28, _model.HeightPx * 0.03);
            _model.KeyboardButton = (_model.WidthPx - r * 2.2, _model.HeightPx - r * 2.2, r);
            _kbHit = new KeyboardHit(_model.KeyboardButton.Value.X, _model.KeyboardButton.Value.Y, r);
        }
        else
        {
            _model.KeyboardButton = null;
            _kbHit = null;
        }
    }

    // ---- Hiệu chuẩn ---------------------------------------------------------------------------

    /// <summary>calib_start: phủ đen.</summary>
    public void StartCalibration() => Ui(() =>
    {
        _model.Calibration = [new PatternRect(0, 0, _model.WidthPx, _model.HeightPx, PatternColor.Black)];
        UpdateKeyboardButton();
        Refresh();
    });

    /// <summary>
    /// calib_show: vẽ mẫu rồi chờ khung lên màn (2 lần RequestAnimationFrame ≈ sau vsync) + 50 ms (protocol.md §4).
    /// </summary>
    public async Task<CalibShownInfo> ShowCalibrationAsync(CalibShowMessage message, CancellationToken ct)
    {
        var display = _display;
        int w = display?.WidthPx ?? _model.WidthPx, h = display?.HeightPx ?? _model.HeightPx;
        var prims = CalibrationPattern.Build(message, w, h);
        var rendered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        Ui(() =>
        {
            _model.Calibration = prims;
            UpdateKeyboardButton();
            Refresh();
            if (_window is { IsVisible: true } win)
                win.RequestAnimationFrame(_ => win.RequestAnimationFrame(_ => rendered.TrySetResult()));
            else
                rendered.TrySetResult();
        });
        using (ct.Register(() => rendered.TrySetCanceled()))
        {
            var timeout = Task.Delay(500, ct);
            await Task.WhenAny(rendered.Task, timeout).ConfigureAwait(false);
        }
        await Task.Delay(50, ct).ConfigureAwait(false);
        if (display is null) Log.Warning("calib_show with no display selected");
        return new CalibShownInfo(_clock.NowUs, w, h);
    }

    /// <summary>calib_hide.</summary>
    public void HideCalibration() => Ui(() =>
    {
        _model.Calibration = null;
        UpdateKeyboardButton();
        Refresh();
    });

    // ---- Chạm, thông báo ---------------------------------------------------------------------

    /// <summary>Khung chạm (từ luồng pipeline) để vẽ vòng tròn.</summary>
    public void OnFrames(IReadOnlyList<TouchFrame> frames)
    {
        var d = _display;
        if (d is null || !_model.ShowRings) return;
        var copy = frames.ToArray();
        long now = _clock.NowUs;
        Ui(() =>
        {
            foreach (var f in copy)
            {
                double x = f.Px - d.X, y = f.Py - d.Y;
                switch (f.Phase)
                {
                    case TouchPhase.Down:
                        _model.Rings[f.Id] = new RingState { X = x, Y = y, SizePx = f.SizePx, DownUs = now };
                        break;
                    case TouchPhase.Update when _model.Rings.TryGetValue(f.Id, out var r):
                        r.X = x; r.Y = y; r.SizePx = f.SizePx;
                        break;
                    case TouchPhase.Up when _model.Rings.TryGetValue(f.Id, out var r2):
                        r2.UpUs = now;
                        break;
                }
            }
            _lastActivityUs = now;
            Refresh();
        });
    }

    /// <summary>Thông báo ngắn (mặc định 3 s).</summary>
    public void ShowToast(string text, TimeSpan? duration = null)
    {
        long until = _clock.NowUs + (long)(duration ?? TimeSpan.FromSeconds(3)).TotalMicroseconds;
        Ui(() =>
        {
            _model.Toasts.RemoveAll(t => t.Text == text);
            _model.Toasts.Add(new Toast(text, until));
            if (_model.Toasts.Count > 3) _model.Toasts.RemoveAt(0);
            Refresh();
        });
    }

    // ---- Trình mở app ------------------------------------------------------------------------

    /// <summary>Hiện lưới app (4 ngón vuốt lên).</summary>
    public void ShowLauncher(IReadOnlyList<LauncherItem> items) => Ui(() =>
    {
        var tiles = OverlayModel.LayoutLauncher(items, _model.WidthPx, _model.HeightPx);
        _model.Launcher = tiles;
        _launcherHit = tiles;
        Refresh();
    });

    /// <summary>Ẩn lưới app.</summary>
    public void HideLauncher() => Ui(() =>
    {
        _model.Launcher = null;
        _launcherHit = null;
        Refresh();
    });

    // ---- Vẽ chú thích ------------------------------------------------------------------------

    /// <summary>Bật/tắt chế độ vẽ (điểm chạm thành nét vẽ, không gửi sang HĐH).</summary>
    public bool AnnotationEnabled
    {
        get => _annotating;
        set { _annotating = value; Ui(() => { _model.Annotating = value; if (!value) _model.Strokes.Clear(); Refresh(); }); }
    }

    /// <summary>Xoá nét vẽ.</summary>
    public void ClearAnnotations() => Ui(() => { _model.Strokes.Clear(); Refresh(); });

    // ---- Bài kiểm tra độ chính xác ------------------------------------------------------------

    /// <summary>Bắt đầu bài kiểm tra 5×5 × 3 lần chạm.</summary>
    public void StartAccuracyTest(AccuracyTest test)
    {
        lock (_accLock) _accuracy = test;
        UpdateAccuracyUi();
    }

    /// <summary>Huỷ bài kiểm tra.</summary>
    public void CancelAccuracyTest()
    {
        lock (_accLock) _accuracy = null;
        Ui(() => { _model.AccuracyTarget = null; _model.AccuracyText = null; Refresh(); });
    }

    /// <summary>Bài kiểm tra đang chạy.</summary>
    public bool AccuracyTestRunning { get { lock (_accLock) return _accuracy is not null; } }

    private void UpdateAccuracyUi()
    {
        AccuracyTarget? t;
        string text;
        lock (_accLock)
        {
            t = _accuracy?.Current;
            text = _accuracy is null ? "" : $"{_accuracy.Completed + 1}/{_accuracy.TotalTaps}";
        }
        Ui(() =>
        {
            _model.AccuracyTarget = t is null ? null : (t.Nx * _model.WidthPx, t.Ny * _model.HeightPx);
            _model.AccuracyText = t is null ? null : text;
            Refresh();
        });
    }

    private void OnAccuracyTap(double localX, double localY)
    {
        AccuracyResult? done = null;
        var d = _display;
        lock (_accLock)
        {
            if (_accuracy is null || d is null) return;
            _accuracy.RecordTap(localX, localY, d.WidthPx, d.HeightPx, MmPerPx);
            if (_accuracy.IsComplete) { done = _accuracy.Result(); _accuracy = null; }
        }
        UpdateAccuracyUi();
        if (done is not null)
        {
            Log.Information("Accuracy test done: mean {Mean:F1} mm, p95 {P95:F1} mm", done.MeanMm, done.P95Mm);
            try { AccuracyCompleted?.Invoke(done); } catch (Exception ex) { Log.Warning(ex, "AccuracyCompleted handler failed"); }
        }
    }

    // ---- Cửa sổ & vòng làm tươi --------------------------------------------------------------

    private void Ui(Action a)
    {
        if (Dispatcher.UIThread.CheckAccess()) Safe(a);
        else Dispatcher.UIThread.Post(() => Safe(a));
    }

    private static void Safe(Action a)
    {
        try { a(); } catch (Exception ex) { Log.Error(ex, "Overlay UI error"); }
    }

    private void Refresh()
    {
        long now = _clock.NowUs;
        // dọn vòng/thông báo hết hạn
        foreach (var id in _model.Rings.Where(kv => kv.Value.UpUs is { } up && now - up > 300_000).Select(kv => kv.Key).ToList())
            _model.Rings.Remove(id);
        _model.Toasts.RemoveAll(t => t.UntilUs <= now);

        bool need = _display is not null && _model.HasContent(now);
        if (need)
        {
            if (_window is null)
            {
                _surface = new OverlaySurface(_model, () => _clock.NowUs);
                _window = new OverlayWindow(_surface);
                _window.FitTo(_display);
            }
            if (!_window.IsVisible)
            {
                _window.FitTo(_display);
                _window.Show();
            }
            _surface!.InvalidateVisual();
        }
        else if (_window is { IsVisible: true } && now - _lastActivityUs > 3_000_000)
        {
            _window.Hide();
        }
        else _surface?.InvalidateVisual();

        bool animating = _model.Rings.Count > 0 || _model.Toasts.Count > 0;
        if (animating && _timer is null)
        {
            _timer = new DispatcherTimer(TimeSpan.FromMilliseconds(16), DispatcherPriority.Render, (_, _) => Refresh());
            _timer.Start();
        }
        else if (!animating && _timer is not null && now - _lastActivityUs > 3_000_000)
        {
            _timer.Stop();
            _timer = null;
        }
    }

    /// <inheritdoc />
    public void Dispose() => Ui(() =>
    {
        _timer?.Stop();
        _window?.Close();
        _window = null;
    });

    private (double X, double Y)? Local(in TouchFrame f)
    {
        var d = _display;
        if (d is null) return null;
        double x = f.Px - d.X, y = f.Py - d.Y;
        if (x < 0 || y < 0 || x >= d.WidthPx || y >= d.HeightPx) return null;
        return (x, y);
    }

    // ---- Bộ chặn -----------------------------------------------------------------------------

    private sealed class KeyboardButtonInterceptor(OverlayController o) : ITouchInterceptor
    {
        public bool IsActive => o._kbHit is not null;

        public bool TryClaim(in TouchFrame down)
        {
            if (o._kbHit is not { } hit || o.Local(down) is not { } p) return false;
            double dx = p.X - hit.X, dy = p.Y - hit.Y;
            return dx * dx + dy * dy <= hit.R * hit.R * 1.5;
        }

        public void OnFrame(in TouchFrame frame)
        {
            if (frame.Phase != TouchPhase.Up || frame.Canceled) return;
            try { o.KeyboardButtonPressed?.Invoke(); } catch (Exception ex) { Log.Warning(ex, "Keyboard button handler failed"); }
        }
    }

    private sealed class LauncherInterceptor(OverlayController o) : ITouchInterceptor
    {
        private LauncherTile? _pressed;

        public bool IsActive => o._launcherHit is not null;

        public bool TryClaim(in TouchFrame down) => true; // lưới mở: nhận mọi chạm

        public void OnFrame(in TouchFrame frame)
        {
            var p = o.Local(frame);
            if (frame.Phase == TouchPhase.Down)
            {
                _pressed = p is { } q ? o._launcherHit?.FirstOrDefault(t => q.X >= t.X && q.X <= t.X + t.W && q.Y >= t.Y && q.Y <= t.Y + t.H) : null;
                return;
            }
            if (frame.Phase != TouchPhase.Up) return;
            var chosen = _pressed;
            _pressed = null;
            o.HideLauncher();
            if (chosen is not null && !frame.Canceled)
            {
                try { o.LauncherItemChosen?.Invoke(chosen.Item); } catch (Exception ex) { Log.Warning(ex, "Launcher handler failed"); }
            }
        }
    }

    private sealed class AccuracyInterceptor(OverlayController o) : ITouchInterceptor
    {
        private (double X, double Y)? _last;

        public bool IsActive => o.AccuracyTestRunning;

        public bool TryClaim(in TouchFrame down) => true;

        public void OnFrame(in TouchFrame frame)
        {
            if (o.Local(frame) is { } p && frame.Phase != TouchPhase.Up) _last = p;
            if (frame.Phase == TouchPhase.Up && _last is { } at && !frame.Canceled)
            {
                _last = null;
                o.OnAccuracyTap(at.X, at.Y);
            }
        }
    }

    private sealed class AnnotationInterceptor(OverlayController o) : ITouchInterceptor
    {
        private readonly Dictionary<int, List<(double X, double Y)>> _active = new(); // chỉ dùng trên luồng UI

        public bool IsActive => o._annotating;

        public bool TryClaim(in TouchFrame down) => o.Local(down) is not null;

        public void OnFrame(in TouchFrame frame)
        {
            if (o.Local(frame) is not { } p) return;
            var phase = frame.Phase;
            int id = frame.Id;
            o.Ui(() =>
            {
                if (phase == TouchPhase.Down || !_active.TryGetValue(id, out var stroke))
                {
                    stroke = [p];
                    _active[id] = stroke;
                    o._model.Strokes.Add(stroke);
                }
                else stroke.Add(p);
                if (phase == TouchPhase.Up) _active.Remove(id);
                o._lastActivityUs = o._clock.NowUs;
                o.Refresh();
            });
        }
    }
}
