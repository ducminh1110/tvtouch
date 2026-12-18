using System.Collections.Concurrent;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Serilog;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Pairing;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Core.Session;

/// <summary>Tuỳ chọn máy chủ.</summary>
public sealed class HostServerOptions
{
    /// <summary>Cổng TCP (0 = tạm thời, dùng trong test).</summary>
    public int TcpPort { get; set; } = ProtocolConstants.DefaultTcpPort;
    /// <summary>Cổng UDP (0 = tạm thời).</summary>
    public int UdpPort { get; set; } = ProtocolConstants.DefaultUdpPort;
    /// <summary>Địa chỉ bind cố định; null ⇒ mọi IPv4 nội bộ (RFC1918, link-local, loopback), cập nhật khi mạng đổi.</summary>
    public IReadOnlyList<IPAddress>? BindAddresses { get; set; }
    /// <summary>Phiên bản Host.</summary>
    public string HostVersion { get; set; } = "1.0.0";
    /// <summary>Nền tảng.</summary>
    public HostPlatform Platform { get; set; } = PlatformInfo.Current;
    /// <summary>Phiên bản HĐH.</summary>
    public string OsVersion { get; set; } = RuntimeInformation.OSDescription;
    /// <summary>Thời gian tối đa cho bắt tay (không kể chờ người dùng cho phép).</summary>
    public TimeSpan HandshakeTimeout { get; set; } = TimeSpan.FromSeconds(10);
    /// <summary>Chu kỳ ping (protocol.md §4: 2 s).</summary>
    public TimeSpan PingInterval { get; set; } = TimeSpan.FromSeconds(2);
    /// <summary>Không nhận gì trong khoảng này ⇒ đóng phiên.</summary>
    public TimeSpan IdleTimeout { get; set; } = TimeSpan.FromSeconds(10);
}

/// <summary>
/// Máy chủ Host: TCP 47800 (bắt tay + tin điều khiển, một <see cref="SensorSession"/> mỗi kết nối) và UDP 47801 (gói chạm).
/// Chỉ lắng nghe trên địa chỉ nội bộ (spec 7.3), từ chối kết nối từ IP công cộng.
/// Thiết bị đã biết kết nối lại ⇒ thay phiên cũ.
/// </summary>
public sealed class HostServer : IAsyncDisposable
{
    private static readonly ILogger Log = Serilog.Log.ForContext<HostServer>();
    private readonly ConcurrentDictionary<Guid, SensorSession> _sessions = new();
    private readonly Dictionary<IPAddress, TcpListener> _listeners = new();
    private readonly object _bindLock = new();
    private readonly CancellationTokenSource _cts = new();
    private readonly IClock _clock;
    private Timer? _rebindDebounce;
    private bool _started;

    /// <summary>Tạo máy chủ.</summary>
    public HostServer(HostServerOptions options, PairingManager pairing, IDisplayProvider displays, InputPipeline pipeline,
        HostRuntimeState state, SessionEvents? events = null, IClock? clock = null)
    {
        Options = options;
        Pairing = pairing;
        Displays = displays;
        Pipeline = pipeline;
        State = state;
        Events = events ?? new SessionEvents();
        _clock = clock ?? SystemClock.Instance;
        Udp = new UdpReceiver(ResolveUdpTargets);
        Pairing.DeviceRevoked += OnDeviceRevoked;
    }

    /// <summary>Tuỳ chọn.</summary>
    public HostServerOptions Options { get; }
    /// <summary>Ghép đôi.</summary>
    public PairingManager Pairing { get; }
    /// <summary>Nguồn màn hình.</summary>
    public IDisplayProvider Displays { get; }
    /// <summary>Đường ống nhập.</summary>
    public InputPipeline Pipeline { get; }
    /// <summary>Trạng thái cho hello_ack.</summary>
    public HostRuntimeState State { get; }
    /// <summary>Điểm nối sự kiện.</summary>
    public SessionEvents Events { get; set; }
    /// <summary>Bộ nhận UDP.</summary>
    public UdpReceiver Udp { get; }

    /// <summary>Danh sách phiên thay đổi.</summary>
    public event Action? SessionsChanged;
    /// <summary>Lỗi bind (cổng bận...).</summary>
    public event Action<string>? BindError;

    /// <summary>Các phiên hiện có.</summary>
    public IReadOnlyList<SensorSession> Sessions => _sessions.Values.ToList();
    /// <summary>Phiên đang chạy.</summary>
    public IReadOnlyList<SensorSession> RunningSessions => _sessions.Values.Where(s => s.State == SessionState.Running).ToList();

    /// <summary>Điểm cuối TCP đang lắng nghe.</summary>
    public IReadOnlyList<IPEndPoint> TcpEndpoints
    {
        get { lock (_bindLock) return _listeners.Values.Select(l => (IPEndPoint)l.LocalEndpoint).ToList(); }
    }

    /// <summary>Bắt đầu lắng nghe.</summary>
    public void Start()
    {
        if (_started) return;
        _started = true;
        Rebind();
        if (Options.BindAddresses is null)
            NetworkChange.NetworkAddressChanged += OnNetworkAddressChanged;
        Log.Information("Host server started (TCP {Tcp}, UDP {Udp})", string.Join(", ", TcpEndpoints), string.Join(", ", Udp.LocalEndpoints));
    }

    private void OnNetworkAddressChanged(object? sender, EventArgs e)
    {
        _rebindDebounce?.Dispose();
        _rebindDebounce = new Timer(_ => { try { Rebind(); } catch (Exception ex) { Log.Error(ex, "Rebind failed"); } }, null, 500, Timeout.Infinite);
    }

    /// <summary>Bind lại theo danh sách địa chỉ hiện tại (Wi-Fi đổi mạng).</summary>
    public void Rebind()
    {
        var desired = (Options.BindAddresses ?? LanAddresses.GetLocalPrivateIPv4(includeLoopback: true)).Distinct().ToList();
        lock (_bindLock)
        {
            foreach (var gone in _listeners.Keys.Except(desired).ToList())
            {
                try { _listeners[gone].Stop(); } catch { }
                _listeners.Remove(gone);
                Udp.Unbind(gone);
                Log.Information("Stopped listening on {Address}", gone);
            }
            foreach (var addr in desired.Except(_listeners.Keys).ToList())
            {
                if (!LanAddresses.IsPrivate(addr))
                {
                    Log.Warning("Refusing to bind non-private address {Address}", addr);
                    continue;
                }
                try
                {
                    var listener = new TcpListener(addr, Options.TcpPort);
                    listener.Server.ExclusiveAddressUse = OperatingSystem.IsWindows();
                    listener.Start();
                    _listeners[addr] = listener;
                    Udp.Bind(addr, Options.UdpPort);
                    _ = Task.Run(() => AcceptLoopAsync(listener, _cts.Token));
                    Log.Information("TCP listening on {Endpoint}", listener.LocalEndpoint);
                }
                catch (SocketException ex)
                {
                    Log.Error("Cannot bind {Address}: {Error}", addr, ex.Message);
                    BindError?.Invoke($"{addr}: {ex.Message}");
                    if (_listeners.Remove(addr, out var l)) { try { l.Stop(); } catch { } }
                }
            }
        }
    }

    private async Task AcceptLoopAsync(TcpListener listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient client;
            try
            {
                client = await listener.AcceptTcpClientAsync(ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) { return; }
            catch (ObjectDisposedException) { return; }
            catch (SocketException ex)
            {
                if (ex.SocketErrorCode is SocketError.OperationAborted or SocketError.Interrupted || !listener.Server.IsBound) return;
                Log.Warning("Accept failed: {Error}", ex.Message);
                continue;
            }
            catch (InvalidOperationException) { return; }

            try
            {
                var remote = (IPEndPoint)client.Client.RemoteEndPoint!;
                if (!LanAddresses.IsPrivate(remote.Address))
                {
                    Log.Warning("Rejected connection from non-LAN address {Address}", remote.Address);
                    client.Dispose();
                    continue;
                }
                var session = new SensorSession(client, this, _clock);
                _sessions[session.SessionId] = session;
                Log.Information("TCP connection from {Remote}", remote);
                _ = Task.Run(() => session.RunAsync(ct));
            }
            catch (Exception ex)
            {
                Log.Error(ex, "Failed to start session");
                client.Dispose();
            }
        }
    }

    internal void RegisterRunning(SensorSession session)
    {
        foreach (var old in _sessions.Values.Where(s => s.SessionId != session.SessionId && s.DeviceId == session.DeviceId).ToList())
        {
            Log.Information("Device {DeviceId} reconnected; replacing previous session", session.DeviceId);
            Pipeline.ReleaseSource(old, "session replaced");
            _ = old.CloseAsync("replaced");
        }
        SessionsChanged?.Invoke();
    }

    internal void Unregister(SensorSession session, string reason)
    {
        if (_sessions.TryRemove(session.SessionId, out _))
        {
            Pipeline.ReleaseSource(session, "session closed");
            try { Events.OnSessionEnded(session, reason); } catch (Exception ex) { Log.Warning(ex, "OnSessionEnded failed"); }
            SessionsChanged?.Invoke();
        }
    }

    private IReadOnlyList<IUdpSessionTarget> ResolveUdpTargets(IPAddress source)
        => _sessions.Values.Where(s => s.CanReceiveUdp && s.RemoteAddress.Equals(source)).Cast<IUdpSessionTarget>().ToList();

    /// <summary>Dựng hello_ack cho phiên.</summary>
    internal HelloAckMessage BuildHelloAck(SensorSession session) => new()
    {
        HostVersion = Options.HostVersion,
        Os = PlatformInfo.OsName(Options.Platform),
        OsVersion = Options.OsVersion,
        Displays = Displays.GetDisplays().Select(d => d.ToDescriptor()).ToList(),
        Features = new HostFeatures
        {
            MultiTouch = State.MultiTouch && State.InputMode == InputMode.Touch,
            Gestures = State.Gestures,
            InputMode = State.InputMode == InputMode.Mouse ? "mouse" : "touch",
        },
        UdpPort = Udp.PortFor(session.LocalAddress) ?? Options.UdpPort,
        SelectedDisplayId = State.SelectedDisplayId,
        DiagonalInch = State.DiagonalInch,
    };

    /// <summary>Gửi tin tới mọi phiên đang chạy.</summary>
    public async Task BroadcastAsync(Func<TcpMessage> factory)
    {
        foreach (var s in RunningSessions) await s.TrySendAsync(factory()).ConfigureAwait(false);
    }

    /// <summary>Báo Sensor màn đã đổi (spec 6.3).</summary>
    public Task NotifyDisplayChangedAsync(DisplayChange change)
    {
        if (!change.ShouldNotifySensor) return Task.CompletedTask;
        var d = change.New ?? change.Old!;
        return BroadcastAsync(() => new DisplayChangedMessage
        {
            DisplayId = d.Id, WidthPx = change.New?.WidthPx ?? 0, HeightPx = change.New?.HeightPx ?? 0,
            NeedsRecalibration = change.NeedsRecalibration,
        });
    }

    private void OnDeviceRevoked(string deviceId)
    {
        foreach (var s in _sessions.Values.Where(s => s.DeviceId == deviceId).ToList())
            _ = s.CloseAsync("revoked");
    }

    /// <inheritdoc />
    public async ValueTask DisposeAsync()
    {
        NetworkChange.NetworkAddressChanged -= OnNetworkAddressChanged;
        Pairing.DeviceRevoked -= OnDeviceRevoked;
        _rebindDebounce?.Dispose();
        foreach (var s in _sessions.Values.ToList())
        {
            try { await s.CloseAsync("host_shutdown").ConfigureAwait(false); } catch { }
        }
        _cts.Cancel();
        lock (_bindLock)
        {
            foreach (var l in _listeners.Values) { try { l.Stop(); } catch { } }
            _listeners.Clear();
        }
        await Udp.DisposeAsync().ConfigureAwait(false);
        Pipeline.ReleaseAll("host shutdown");
        Log.Information("Host server stopped");
    }
}
