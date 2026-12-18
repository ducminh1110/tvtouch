using System.Net;
using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Threading;
using Serilog;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Platform;
using TVTouch.Host.Core.Diagnostics;
using TVTouch.Host.Core.Discovery;
using TVTouch.Host.Core.Gestures;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Pairing;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Touch;
using TVTouch.Host.Core.Util;
using TVTouch.Host.Injection.Linux;
using TVTouch.Host.Overlay;

namespace TVTouch.Host.App.Runtime;

/// <summary>
/// Gốc kết hợp (composition root): cài đặt, log, kho thiết bị, ghép đôi, máy chủ, mDNS, đường ống nhập, bộ tạo sự kiện,
/// lớp phủ. Mọi thao tác công khai an toàn gọi từ luồng UI.
/// </summary>
public sealed class HostRuntime : IAsyncDisposable, IBuiltInActionHandler
{
    private readonly IClock _clock = SystemClock.Instance;
    private readonly CancellationTokenSource _cts = new();
    private readonly MdnsAdvertiser _mdns = new();
    private readonly DisplayConfigWatcher _watcher = new();
    private InjectorSet _injectors = new(new NullInjector(), null, null, null);
    private Task? _pipelineTask;
    private GlobalHotkey? _hotkey;

    /// <summary>Tạo; gọi <see cref="Start"/> sau khi có cửa sổ (để lấy Screens).</summary>
    public HostRuntime()
    {
        Directory.CreateDirectory(ConfigPaths.ConfigDir);
        Settings = new SettingsStore(ConfigPaths.SettingsFile);
        L.SetLanguage(Settings.Current.Language);
        Store = new PairedDeviceStore(ConfigPaths.DevicesFile, SecretProtectorFactory.CreateForCurrentPlatform());
        Pairing = new PairingManager(Settings.Current.HostId, Settings.Current.HostName, Store, _clock);
        Gestures = GestureMap.Load(ConfigPaths.GesturesFile);
        Overlay = new OverlayController(_clock)
        {
            ShowTouchRings = Settings.Current.ShowTouchRings,
            ShowKeyboardButton = Settings.Current.ShowKeyboardButton,
        };
        var t = Settings.Current.Touch;
        Recognizer = new GestureRecognizer(Gestures) { InputMode = Settings.Current.InputMode };
        Pipeline = new InputPipeline(new TouchTable(t.EffectiveReleaseTimeoutMs, t.EffectiveReupdateMs), Recognizer, new NullInjector(), _clock)
        {
            HoverMovesCursor = t.HoverMovesCursor,
        };
        foreach (var i in Overlay.Interceptors) Pipeline.AddInterceptor(i);
        Pipeline.FramesObserved += Overlay.OnFrames;
        State = new HostRuntimeState
        {
            SelectedDisplayId = Settings.Current.SelectedDisplayId,
            DiagonalInch = Settings.Current.DiagonalInch,
            InputMode = Settings.Current.InputMode,
            Touch = t.Clone(),
        };
        Overlay.KeyboardButtonPressed += VirtualKeyboard.Show;
        Overlay.LauncherItemChosen += LaunchItem;
    }

    /// <summary>Cài đặt.</summary>
    public SettingsStore Settings { get; }
    /// <summary>Kho thiết bị.</summary>
    public PairedDeviceStore Store { get; }
    /// <summary>Ghép đôi.</summary>
    public PairingManager Pairing { get; }
    /// <summary>Bảng cử chỉ.</summary>
    public GestureMap Gestures { get; private set; }
    /// <summary>Bộ nhận dạng cử chỉ.</summary>
    public GestureRecognizer Recognizer { get; }
    /// <summary>Đường ống nhập.</summary>
    public InputPipeline Pipeline { get; }
    /// <summary>Lớp phủ.</summary>
    public OverlayController Overlay { get; }
    /// <summary>Trạng thái chia sẻ với phiên.</summary>
    public HostRuntimeState State { get; }
    /// <summary>Máy chủ (sau Start).</summary>
    public HostServer? Server { get; private set; }
    /// <summary>Danh sách màn.</summary>
    public AvaloniaDisplayProvider? Displays { get; private set; }
    /// <summary>Bộ ánh xạ hiện tại.</summary>
    public CoordinateMapper? Mapper { get; private set; }
    /// <summary>Lỗi khởi tạo bộ tạo sự kiện (null nếu ổn).</summary>
    public string? InjectorError => _injectors.Error;
    /// <summary>Lỗi mở cổng.</summary>
    public string? BindError { get; private set; }
    /// <summary>Phím tắt toàn cục đã đăng ký.</summary>
    public bool HotkeyRegistered => _hotkey?.Registered == true;
    /// <summary>Đang ghi phiên.</summary>
    public SessionRecorder? Recorder => Pipeline.Recorder;

    /// <summary>Trạng thái thay đổi (luồng bất kỳ).</summary>
    public event Action? StatusChanged;
    /// <summary>Yêu cầu chấp thuận ghép mã (UI hiện hộp thoại).</summary>
    public Func<string, CancellationToken, Task<bool>>? ApprovalPrompt { get; set; }

    /// <summary>Phát StatusChanged.</summary>
    public void RaiseStatusChanged()
    {
        try { StatusChanged?.Invoke(); } catch (Exception ex) { Log.Warning(ex, "StatusChanged handler failed"); }
    }

    /// <summary>Khởi động mọi dịch vụ.</summary>
    public void Start(Screens screens)
    {
        Displays = new AvaloniaDisplayProvider(screens);
        Displays.DisplaysChanged += OnDisplaysChanged;
        Pairing.ApprovalCallback = (name, ct) => ApprovalPrompt?.Invoke(name, ct) ?? Task.FromResult(false);
        Pairing.OfferChanged += RaiseStatusChanged;
        Store.Changed += RaiseStatusChanged;

        ApplyDisplay(reinitInjector: true);

        var exec = new GestureActionExecutor(_injectors.Keyboard, new ProcessLauncher(), PlatformInfo.Current, this);
        Pipeline.Executor = exec;
        Pipeline.Enabled = true;
        _pipelineTask = Task.Run(() => Pipeline.RunAsync(_cts.Token));

        Server = new HostServer(new HostServerOptions
        {
            TcpPort = Settings.Current.TcpPort,
            UdpPort = Settings.Current.UdpPort,
            HostVersion = typeof(HostRuntime).Assembly.GetName().Version?.ToString(3) ?? "1.0.0",
        }, Pairing, Displays, Pipeline, State, null, _clock);
        Server.Events = new AppSessionEvents(this, Overlay);
        Server.SessionsChanged += RaiseStatusChanged;
        Server.BindError += e => { BindError = e; RaiseStatusChanged(); };
        Server.Start();

        _mdns.Start(Settings.Current.HostName, Settings.Current.HostId, PlatformInfo.OsName(PlatformInfo.Current), Settings.Current.TcpPort);

        _hotkey = new GlobalHotkey(() => Dispatcher.UIThread.Post(ToggleTouch));
        Log.Information("Host runtime started (host {HostId}, {Os})", Settings.Current.HostId, PlatformInfo.Current);
        // Dev/test only: in liên kết ghép đôi ra stdout (dùng với tools/sensor-sim). Không ghi vào log.
        if (Environment.GetCommandLineArgs().Contains("--print-pairing-uri"))
            Console.WriteLine("PAIRING_URI " + CurrentPairingUri.Build());
    }

    // ---- Màn & bộ tạo sự kiện ----------------------------------------------------------------

    private DisplayInfo? CurrentDisplay()
        => Displays is null ? null : DisplaySelector.Select(Displays.GetDisplays(), State.SelectedDisplayId);

    private void ApplyDisplay(bool reinitInjector)
    {
        var display = CurrentDisplay() ?? StaticDisplayProvider.Default1080p;
        Mapper = new CoordinateMapper(display, State.DiagonalInch);
        Pipeline.SetMapper(Mapper);
        Recognizer.MmPerPx = Mapper.MmPerPx;
        Overlay.SetDisplay(display);
        Overlay.MmPerPx = Mapper.MmPerPx;
        _watcher.Track(display);
        if (Displays is not null && OperatingSystem.IsLinux())
        {
            var all = Displays.GetDisplays();
            if (all.Count > 0)
            {
                int x0 = all.Min(d => d.X), y0 = all.Min(d => d.Y);
                LinuxDesktop.Bounds = (x0, y0, all.Max(d => d.X + d.WidthPx) - x0, all.Max(d => d.Y + d.HeightPx) - y0);
            }
        }
        var ctx = new InjectorContext(display, Mapper.MmPerPx, State.Touch);
        if (reinitInjector)
        {
            var old = _injectors;
            _injectors = InjectorFactory.Create(State.InputMode, ctx, _clock);
            Pipeline.ReleaseAll("injector change");
            Pipeline.SwapInjector(_injectors.Touch);
            if (Pipeline.Executor is not null)
                Pipeline.Executor = new GestureActionExecutor(_injectors.Keyboard, new ProcessLauncher(), PlatformInfo.Current, this);
            try { old.Touch.Dispose(); } catch { }
            if (!ReferenceEquals(old.Keyboard, _injectors.Keyboard)) try { old.Keyboard?.Dispose(); } catch { }
            if (!ReferenceEquals(old.Mouse, _injectors.Mouse)) try { old.Mouse?.Dispose(); } catch { }
        }
        else
        {
            try { _injectors.Touch.UpdateContext(ctx); _injectors.Mouse?.UpdateContext(ctx); }
            catch (Exception ex) { Log.Warning(ex, "Injector UpdateContext failed"); }
        }
        Log.Information("Target display {Id} {W}x{H} ({Source}, {MmPerPx:0.000} mm/px)", display.Id, display.WidthPx, display.HeightPx, Mapper.PhysicalSizeSource, Mapper.MmPerPx);
        RaiseStatusChanged();
    }

    private void OnDisplaysChanged()
    {
        Dispatcher.UIThread.Post(() =>
        {
            var change = _watcher.Evaluate(Displays!.GetDisplays());
            ApplyDisplay(reinitInjector: false);
            if (change.ShouldNotifySensor && Server is not null)
            {
                if (change.NeedsRecalibration) Overlay.ShowToast(L.ToastMoved);
                _ = Server.NotifyDisplayChangedAsync(change);
            }
        });
    }

    /// <summary>Chọn màn tivi (từ giao diện hoặc từ Sensor).</summary>
    public void SelectDisplay(string displayId, double? diagonalInch, bool fromSensor)
    {
        Dispatcher.UIThread.Post(() =>
        {
            State.SelectedDisplayId = displayId;
            if (diagonalInch is > 0) State.DiagonalInch = diagonalInch;
            Settings.Update(s => { s.SelectedDisplayId = displayId; if (diagonalInch is > 0) s.DiagonalInch = diagonalInch; });
            ApplyDisplay(reinitInjector: false);
            if (!fromSensor && Server is not null)
                _ = Server.BroadcastAsync(() => new SelectDisplayMessage { DisplayId = displayId, DiagonalInch = State.DiagonalInch });
        });
    }

    /// <summary>Đổi chế độ nhập.</summary>
    public void SetInputMode(InputMode mode)
    {
        State.InputMode = mode;
        Recognizer.InputMode = mode;
        Settings.Update(s => s.InputMode = mode);
        ApplyDisplay(reinitInjector: true);
    }

    /// <summary>Nhận config từ Sensor: hợp nhất, lưu, áp thời gian (protocol.md §4 config 2 chiều).</summary>
    public void ApplySensorConfig(JsonObject? touch)
    {
        if (touch is null) return;
        try
        {
            var merged = State.Touch.Merge(touch);
            State.Touch = merged;
            Settings.Update(s => s.Touch = merged.Clone());
            Pipeline.ApplyTimings(merged.EffectiveReleaseTimeoutMs, merged.EffectiveReupdateMs);
            Pipeline.HoverMovesCursor = merged.HoverMovesCursor;
            Log.Information("Touch config updated from Sensor");
        }
        catch (Exception ex) { Log.Warning(ex, "Invalid config from Sensor"); }
    }

    /// <summary>Đặt tuỳ chọn và gửi config cho Sensor.</summary>
    public void UpdateTouchConfig(Action<TouchConfig> mutate)
    {
        var c = State.Touch.Clone();
        mutate(c);
        State.Touch = c;
        Settings.Update(s => s.Touch = c.Clone());
        Pipeline.ApplyTimings(c.EffectiveReleaseTimeoutMs, c.EffectiveReupdateMs);
        Pipeline.HoverMovesCursor = c.HoverMovesCursor;
        if (Server is not null) _ = Server.BroadcastAsync(() => new ConfigMessage { Touch = c.ToJsonObject() });
    }

    /// <summary>
    /// "Hiệu chuẩn lại": giao thức v1 không có tin H→S yêu cầu hiệu chuẩn, nên Host gửi
    /// <c>display_changed{needsRecalibration:true}</c> cho màn đang chọn (xem DECISIONS-host.md).
    /// </summary>
    public void RequestRecalibration()
    {
        var d = CurrentDisplay();
        if (Server is null || d is null) return;
        _ = Server.BroadcastAsync(() => new DisplayChangedMessage { DisplayId = d.Id, WidthPx = d.WidthPx, HeightPx = d.HeightPx, NeedsRecalibration = true });
        Log.Information("Recalibration requested by user");
    }

    /// <summary>Bật/tắt nhận chạm.</summary>
    public void ToggleTouch()
    {
        Pipeline.Enabled = !Pipeline.Enabled;
        Overlay.ShowToast(Pipeline.Enabled ? L.ToastTouchOn : L.ToastTouchOff);
        Log.Information("Touch input {State}", Pipeline.Enabled ? "enabled" : "disabled");
        RaiseStatusChanged();
    }

    /// <summary>Lưu bảng cử chỉ.</summary>
    public void SaveGestures(GestureMap map)
    {
        Gestures = map;
        Recognizer.Map = map;
        try { map.Save(ConfigPaths.GesturesFile); } catch (Exception ex) { Log.Error(ex, "Cannot save gestures"); }
    }

    /// <summary>Bật/tắt vẽ chú thích.</summary>
    public void SetAnnotation(bool on)
    {
        Overlay.AnnotationEnabled = on;
        Recognizer.AnnotationMode = on;
    }

    /// <summary>Bắt đầu/dừng ghi phiên chạm (JSONL).</summary>
    public string? ToggleRecording()
    {
        if (Pipeline.Recorder is { } r)
        {
            Pipeline.Recorder = null;
            r.Dispose();
            return null;
        }
        Directory.CreateDirectory(ConfigPaths.RecordingsDir);
        var path = Path.Combine(ConfigPaths.RecordingsDir, $"touch-{DateTime.Now:yyyyMMdd-HHmmss}.jsonl");
        Pipeline.Recorder = new SessionRecorder(path);
        return path;
    }

    // ---- Hành động tích hợp -----------------------------------------------------------------

    /// <inheritdoc />
    public bool Execute(BuiltInAction action, RecognizedGesture gesture)
    {
        switch (action)
        {
            case BuiltInAction.RightClick when _injectors.Mouse is { } m:
                m.ButtonDown(MouseButton.Right, gesture.Px, gesture.Py);
                m.ButtonUp(MouseButton.Right, gesture.Px, gesture.Py);
                return true;
            case BuiltInAction.AppLauncher:
                Overlay.ShowLauncher(Settings.Current.Launcher);
                return true;
            case BuiltInAction.ToggleTouch:
                Dispatcher.UIThread.Post(ToggleTouch);
                return true;
            case BuiltInAction.VirtualKeyboard:
                VirtualKeyboard.Show();
                return true;
            case BuiltInAction.ClearAnnotations:
                Overlay.ClearAnnotations();
                return true;
            default:
                return false; // TaskView/ShowDesktop: executor gửi phím theo nền tảng
        }
    }

    private void LaunchItem(LauncherItem item)
    {
        var launcher = new ProcessLauncher();
        if (!string.IsNullOrWhiteSpace(item.Url) && GestureActionExecutor.IsSafeUrl(item.Url)) launcher.OpenUrl(item.Url!);
        else if (!string.IsNullOrWhiteSpace(item.Path)) launcher.Launch(item.Path!, item.Args);
    }

    // ---- Ghép đôi -----------------------------------------------------------------------------

    /// <summary>Địa chỉ dùng cho QR.</summary>
    public IPAddress PairingAddress => LanAddresses.PreferredPairingAddress() ?? IPAddress.Loopback;

    /// <summary>URI QR hiện tại.</summary>
    public PairingUri CurrentPairingUri => Pairing.BuildUri(PairingAddress.ToString(), Settings.Current.TcpPort);

    /// <inheritdoc />
    public async ValueTask DisposeAsync()
    {
        _hotkey?.Dispose();
        _mdns.Dispose();
        if (Server is not null) await Server.DisposeAsync().ConfigureAwait(false);
        Pipeline.ReleaseAll("shutdown");
        _cts.Cancel();
        if (_pipelineTask is not null) { try { await _pipelineTask.ConfigureAwait(false); } catch (OperationCanceledException) { } }
        Pipeline.Recorder?.Dispose();
        try { _injectors.Touch.Dispose(); _injectors.Keyboard?.Dispose(); _injectors.Mouse?.Dispose(); } catch { }
        Overlay.Dispose();
        Log.Information("Host runtime stopped");
    }
}
