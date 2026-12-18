using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Serilog;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Core.Session;

/// <summary>Trạng thái phiên.</summary>
public enum SessionState
{
    /// <summary>Đang bắt tay.</summary>
    Handshaking,
    /// <summary>Chờ người dùng cho phép.</summary>
    AwaitingApproval,
    /// <summary>Chờ hello.</summary>
    AwaitingHello,
    /// <summary>Đang chạy.</summary>
    Running,
    /// <summary>Đã đóng.</summary>
    Closed,
}

/// <summary>
/// Một kết nối Sensor (TCP 47800): bắt tay đúng protocol.md §3.2, rồi xử lý tin §4, ping mỗi 2 s, đồng bộ đồng hồ.
/// Không bao giờ ném ra ngoài vì dữ liệu hỏng: lỗi ⇒ log và đóng phiên.
/// </summary>
public sealed class SensorSession : IUdpSessionTarget
{
    private readonly ILogger _log;
    private readonly TcpClient _client;
    private readonly HostServer _server;
    private readonly IClock _clock;
    private readonly CancellationTokenSource _cts = new();
    private readonly SemaphoreSlim _sendLock = new(1, 1);
    private NetworkStream? _stream;
    private IAead? _tcpAead;
    private IAead? _udpAead;
    private byte[] _udpSalt = [];
    private long _nextId;
    private long _lastReceivedUs;
    private string _closeReason = "closed";
    private int _closed;

    internal SensorSession(TcpClient client, HostServer server, IClock clock)
    {
        _client = client;
        _server = server;
        _clock = clock;
        var remote = (IPEndPoint)client.Client.RemoteEndPoint!;
        RemoteAddress = remote.Address.IsIPv4MappedToIPv6 ? remote.Address.MapToIPv4() : remote.Address;
        var local = (IPEndPoint)client.Client.LocalEndPoint!;
        LocalAddress = local.Address.IsIPv4MappedToIPv6 ? local.Address.MapToIPv4() : local.Address;
        _log = Log.ForContext<SensorSession>().ForContext("SessionId", SessionId).ForContext("Remote", RemoteAddress.ToString());
    }

    /// <summary>ID phiên (nội bộ).</summary>
    public Guid SessionId { get; } = Guid.NewGuid();
    /// <summary>IP Sensor.</summary>
    public IPAddress RemoteAddress { get; }
    /// <summary>IP cục bộ nhận kết nối.</summary>
    public IPAddress LocalAddress { get; }
    /// <summary>deviceId sau session_init.</summary>
    public string? DeviceId { get; private set; }
    /// <summary>Tên thiết bị.</summary>
    public string DeviceName { get; private set; } = "";
    /// <summary>Mode ghép.</summary>
    public string PairingMode { get; private set; } = "";
    /// <summary>Trạng thái.</summary>
    public SessionState State { get; private set; } = SessionState.Handshaking;
    /// <summary>Tin hello.</summary>
    public HelloMessage? Hello { get; private set; }
    /// <summary>Số liệu gần nhất.</summary>
    public StatsMessage? LastStats { get; private set; }
    /// <summary>Trạng thái Sensor (<c>state</c>).</summary>
    public string? SensorState { get; private set; }
    /// <summary>Đồng bộ đồng hồ.</summary>
    public ClockSync Clock { get; } = new();
    /// <summary>Bộ đếm UDP của phiên.</summary>
    public UdpCounters Counters { get; } = new();
    /// <summary>Thời điểm bắt đầu.</summary>
    public DateTimeOffset StartedAt { get; } = DateTimeOffset.Now;
    /// <summary>Lý do đóng.</summary>
    public string CloseReason => _closeReason;

    IAead IUdpSessionTarget.UdpAead => _udpAead ?? throw new InvalidOperationException("No UDP key");
    ReadOnlySpan<byte> IUdpSessionTarget.UdpSalt => _udpSalt;
    /// <inheritdoc />
    public uint LastSeq { get; set; }

    /// <summary>Đã có khoá UDP (nhận gói được).</summary>
    public bool CanReceiveUdp => _udpAead is not null && State == SessionState.Running;

    void IUdpSessionTarget.OnTouchPacket(UdpTouchPacket packet) => _server.Pipeline.OnPacket(packet, this, Clock.OffsetUs);

    /// <summary>Chạy phiên tới khi đóng.</summary>
    internal async Task RunAsync(CancellationToken serverToken)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(serverToken, _cts.Token);
        var ct = linked.Token;
        try
        {
            _client.NoDelay = true;
            _stream = _client.GetStream();
            _lastReceivedUs = _clock.NowUs;
            if (!await HandshakeAsync(ct).ConfigureAwait(false)) return;
            _ = Task.Run(() => PingLoopAsync(ct), CancellationToken.None);
            await MessageLoopAsync(ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) { }
        catch (ProtocolException ex) { _closeReason = "protocol: " + ex.Message; _log.Warning("Protocol error: {Error}", ex.Message); }
        catch (IOException ex) { _closeReason = "io"; _log.Information("Connection lost: {Error}", ex.Message); }
        catch (SocketException ex) { _closeReason = "socket"; _log.Information("Socket error: {Error}", ex.Message); }
        catch (Exception ex) { _closeReason = "error"; _log.Error(ex, "Session failed"); }
        finally
        {
            await CloseInternalAsync(null).ConfigureAwait(false);
        }
    }

    // ---- Bắt tay ------------------------------------------------------------------

    private async Task<bool> HandshakeAsync(CancellationToken ct)
    {
        using var hsCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        hsCts.CancelAfter(_server.Options.HandshakeTimeout);
        var hct = hsCts.Token;

        // 1) session_init (bản rõ)
        var body = await TcpFraming.ReadFrameAsync(_stream!, hct).ConfigureAwait(false);
        if (body is null) { _closeReason = "eof before session_init"; return false; }
        SessionInitMessage init;
        try { init = MessageCodec.Parse<SessionInitMessage>(body); }
        catch (JsonException ex) { _closeReason = "bad session_init"; _log.Warning("Invalid session_init: {Error}", ex.Message); return false; }

        if (init.V != ProtocolConstants.Version)
        {
            await SendPlainErrorAsync(ErrorCodes.Version, $"Unsupported protocol version {init.V}", hct).ConfigureAwait(false);
            return false;
        }
        if (!Base64Url.TryDecode(init.Nonce, out var nonceS) || nonceS.Length != ProtocolConstants.SessionNonceLength ||
            string.IsNullOrWhiteSpace(init.DeviceId) || init.DeviceId.Length > 128)
        {
            _closeReason = "bad session_init fields";
            _log.Warning("session_init has invalid nonce/deviceId");
            return false;
        }
        DeviceId = init.DeviceId;
        DeviceName = Truncate(string.IsNullOrWhiteSpace(init.DeviceName) ? "iPhone" : init.DeviceName, 64);
        PairingMode = init.Pairing;
        _log.Information("session_init from device {DeviceId} ({DeviceName}), pairing={Pairing}", DeviceId, DeviceName, PairingMode);

        var pairing = _server.Pairing;
        byte[]? secret;
        switch (init.Pairing)
        {
            case "known":
                if (!pairing.Store.TryGetSecret(init.DeviceId, out var known))
                {
                    await SendPlainErrorAsync(ErrorCodes.UnknownDevice, "Device is not paired with this host", hct).ConfigureAwait(false);
                    return false;
                }
                secret = known;
                break;
            case "qr":
                secret = pairing.GetQrSecret();
                if (secret is null)
                {
                    await SendPlainErrorAsync(ErrorCodes.NoPairingOffer, "QR pairing is not open", hct).ConfigureAwait(false);
                    return false;
                }
                break;
            case "code":
                if (!pairing.TryBeginCodeAttempt(out var codeSecret, out bool limited))
                {
                    await SendPlainErrorAsync(limited ? ErrorCodes.RateLimited : ErrorCodes.NoPairingOffer,
                        limited ? "Too many wrong codes, try again in a minute" : "Code pairing is not open", hct).ConfigureAwait(false);
                    return false;
                }
                secret = codeSecret;
                break;
            default:
                await SendPlainErrorAsync(ErrorCodes.NoPairingOffer, "Unsupported pairing mode", hct).ConfigureAwait(false);
                return false;
        }

        // 2) session_init_ack
        var nonceH = RandomNumberGenerator.GetBytes(ProtocolConstants.SessionNonceLength);
        await WriteRawAsync(TcpFraming.BuildPlainFrame(MessageCodec.Serialize(new SessionInitAckMessage
        {
            HostId = pairing.HostId, HostName = pairing.HostName, Nonce = Base64Url.Encode(nonceH),
        })), hct).ConfigureAwait(false);

        // 3) khoá
        var keys = SessionKeys.Derive(secret, nonceS, nonceH);
        CryptographicOperations.ZeroMemory(secret);
        _tcpAead = AeadFactory.Create(keys.TcpKey);
        _udpAead = AeadFactory.Create(keys.UdpKey);
        _udpSalt = keys.UdpSalt.ToArray();
        var confirmKey = keys.ConfirmKey.ToArray();
        keys.Clear();

        // 4–5) key_confirm của Sensor
        var kcBody = await TcpFraming.ReadFrameAsync(_stream!, hct).ConfigureAwait(false);
        bool macOk = false;
        if (kcBody is not null && TcpFraming.TryDecryptBody(_tcpAead, kcBody, out var kcJson))
        {
            try
            {
                var kc = MessageCodec.Parse<KeyConfirmMessage>(kcJson);
                var tS = KeyConfirm.Transcript('S', nonceS, nonceH, pairing.HostId, init.DeviceId);
                macOk = Base64Url.TryDecode(kc.Mac, out var mac) && KeyConfirm.Verify(confirmKey, tS, mac);
            }
            catch (JsonException) { macOk = false; }
        }
        if (!macOk)
        {
            if (init.Pairing == "code") pairing.RecordCodeFailure();
            _closeReason = "key confirmation failed";
            _log.Warning("Key confirmation failed (pairing={Pairing})", init.Pairing);
            CryptographicOperations.ZeroMemory(confirmKey);
            return false;
        }
        _lastReceivedUs = _clock.NowUs;
        var tH = KeyConfirm.Transcript('H', nonceS, nonceH, pairing.HostId, init.DeviceId);
        await SendAsync(new KeyConfirmMessage { Mac = Base64Url.Encode(KeyConfirm.ComputeMac(confirmKey, tH)) }, hct).ConfigureAwait(false);
        CryptographicOperations.ZeroMemory(confirmKey);
        _log.Information("Key confirmed");

        // 6) ghép đôi
        if (init.Pairing == "qr")
        {
            var newSecret = pairing.CompletePairing(init.DeviceId, DeviceName, "qr");
            await SendPairCompleteAsync(newSecret, hct).ConfigureAwait(false);
        }
        else if (init.Pairing == "code")
        {
            State = SessionState.AwaitingApproval;
            await SendAsync(new PairPendingMessage { Message = "Đang chờ chấp thuận trên máy tính / Waiting for approval on the computer" }, ct).ConfigureAwait(false);
            bool approved = await pairing.RequestApprovalAsync(DeviceName, ct).ConfigureAwait(false);
            if (!approved)
            {
                pairing.ConsumeOffer("code");
                _log.Information("Code pairing denied by user");
                await SendAsync(new ByeMessage { Reason = "denied" }, ct).ConfigureAwait(false);
                _closeReason = "denied";
                return false;
            }
            var newSecret = pairing.CompletePairing(init.DeviceId, DeviceName, "code");
            await SendPairCompleteAsync(newSecret, ct).ConfigureAwait(false);
        }
        else
        {
            pairing.Store.MarkSeen(init.DeviceId);
        }

        // 7) hello → hello_ack
        State = SessionState.AwaitingHello;
        using var helloCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        helloCts.CancelAfter(_server.Options.HandshakeTimeout);
        while (true)
        {
            var msg = await ReadEncryptedMessageAsync(helloCts.Token).ConfigureAwait(false);
            if (msg is null) { _closeReason = "eof before hello"; return false; }
            if (msg is HelloMessage hello)
            {
                Hello = hello;
                DeviceName = Truncate(string.IsNullOrWhiteSpace(hello.DeviceName) ? DeviceName : hello.DeviceName, 64);
                break;
            }
            if (msg is ByeMessage) { _closeReason = "bye before hello"; return false; }
            if (msg is PingMessage ping) { await ReplyPongAsync(ping, ct).ConfigureAwait(false); continue; }
            _log.Debug("Ignoring {Type} before hello", msg.Type);
        }
        State = SessionState.Running;
        _server.RegisterRunning(this);
        await SendAsync(_server.BuildHelloAck(this), ct).ConfigureAwait(false);
        await SendAsync(new ConfigMessage { Touch = _server.State.Touch.ToJsonObject() }, ct).ConfigureAwait(false);
        _log.Information("Session running: {DeviceName} model={Model} app={App} lidar={Lidar}", DeviceName, Hello!.Model, Hello.AppVersion, Hello.Capabilities.Lidar);
        _server.Events.OnSessionStarted(this);
        return true;
    }

    private Task SendPairCompleteAsync(byte[] secret, CancellationToken ct)
    {
        var msg = new PairCompleteMessage { Secret = Base64Url.Encode(secret), HostId = _server.Pairing.HostId, HostName = _server.Pairing.HostName };
        CryptographicOperations.ZeroMemory(secret);
        _log.Information("Pairing complete ({Mode})", PairingMode);
        return SendAsync(msg, ct);
    }

    private async Task SendPlainErrorAsync(string code, string message, CancellationToken ct)
    {
        _closeReason = "error " + code;
        _log.Information("Handshake rejected: {Code}", code);
        var json = MessageCodec.Serialize(new ErrorMessage { Code = code, Message = message });
        try { await WriteRawAsync(TcpFraming.BuildPlainFrame(json), ct).ConfigureAwait(false); }
        catch (Exception ex) when (ex is IOException or SocketException or OperationCanceledException) { }
    }

    // ---- Vòng tin ---------------------------------------------------------------

    private async Task MessageLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var msg = await ReadEncryptedMessageAsync(ct).ConfigureAwait(false);
            if (msg is null) { _closeReason = "remote closed"; return; }
            try
            {
                if (!await HandleAsync(msg, ct).ConfigureAwait(false)) return;
            }
            catch (OperationCanceledException) { throw; }
            catch (IOException) { throw; }
            catch (Exception ex)
            {
                _log.Error(ex, "Error handling {Type}", msg.Type);
            }
        }
    }

    /// <summary>Đọc và giải mã một tin; null khi EOF. Tin JSON hỏng: log và bỏ qua (đọc tin tiếp).</summary>
    private async Task<WireMessage?> ReadEncryptedMessageAsync(CancellationToken ct)
    {
        while (true)
        {
            var body = await TcpFraming.ReadFrameAsync(_stream!, ct).ConfigureAwait(false);
            if (body is null) return null;
            if (!TcpFraming.TryDecryptBody(_tcpAead!, body, out var json))
                throw new ProtocolException("TCP frame authentication failed");
            _lastReceivedUs = _clock.NowUs;
            try
            {
                var msg = MessageCodec.Parse(json);
                if (msg is UnknownMessage u) { _log.Information("Ignoring unknown message type {Type}", u.Type); continue; }
                return msg;
            }
            catch (JsonException ex)
            {
                _log.Warning("Ignoring malformed message: {Error}", ex.Message);
            }
        }
    }

    private async Task<bool> HandleAsync(WireMessage msg, CancellationToken ct)
    {
        long receivedAt = _lastReceivedUs;
        var ev = _server.Events;
        switch (msg)
        {
            case PingMessage ping:
                await ReplyPongAsync(ping, ct, receivedAt).ConfigureAwait(false);
                break;
            case PongMessage pong:
                Clock.Add(pong.T1, pong.T2, pong.T3, receivedAt);
                break;
            case HelloMessage hello:
                Hello = hello;
                await SendAsync(_server.BuildHelloAck(this), ct).ConfigureAwait(false);
                break;
            case SelectDisplayMessage sel:
                _log.Information("Sensor selected display {DisplayId}", sel.DisplayId);
                ev.OnSelectDisplay(this, sel.DisplayId, sel.DiagonalInch);
                break;
            case CalibStartMessage start:
                _log.Information("calib_start mode={Mode}", start.Mode);
                ev.StartCalibration(this, start.Mode);
                break;
            case CalibShowMessage show:
            {
                var info = await ev.ShowCalibrationAsync(this, show, ct).ConfigureAwait(false);
                await SendAsync(new CalibShownMessage
                {
                    RequestId = show.Id, ShownAt = info.ShownAtUs, Pattern = show.Pattern, WidthPx = info.WidthPx, HeightPx = info.HeightPx,
                }, ct).ConfigureAwait(false);
                break;
            }
            case CalibHideMessage:
                ev.HideCalibration(this);
                break;
            case CalibResultMessage res:
                _log.Information("calib_result ok={Ok} rms={Rms:0.00}px dots={Found}/{Total} reason={Reason}", res.Ok, res.RmsPx, res.DotsFound, res.DotsTotal, res.Reason);
                ev.OnCalibrationResult(this, res);
                break;
            case ConfigMessage cfg:
                ev.OnConfig(this, cfg.Touch);
                break;
            case StateMessage st:
                SensorState = st.State;
                _log.Information("Sensor state {State} ({Reason})", st.State, st.Reason);
                if (st.State is "paused" or "stopped" or "recalibrating" or "calibrating" or "framing")
                    _server.Pipeline.ReleaseSource(this, "sensor " + st.State);
                ev.OnSensorState(this, st.State, st.Reason);
                break;
            case StatsMessage stats:
                LastStats = stats;
                ev.OnStats(this, stats);
                break;
            case ByeMessage bye:
                _closeReason = "bye: " + bye.Reason;
                _log.Information("Sensor said bye: {Reason}", bye.Reason);
                return false;
            default:
                _log.Debug("Ignoring {Type}", msg.Type);
                break;
        }
        return true;
    }

    private Task ReplyPongAsync(PingMessage ping, CancellationToken ct, long? receivedAt = null)
        => SendAsync(new PongMessage { T1 = ping.T1, T2 = receivedAt ?? _clock.NowUs, T3 = _clock.NowUs }, ct);

    private async Task PingLoopAsync(CancellationToken ct)
    {
        try
        {
            using var timer = new PeriodicTimer(_server.Options.PingInterval);
            while (await timer.WaitForNextTickAsync(ct).ConfigureAwait(false))
            {
                if (_clock.NowUs - _lastReceivedUs > (long)_server.Options.IdleTimeout.TotalMicroseconds)
                {
                    _log.Information("Session idle timeout");
                    _closeReason = "idle timeout";
                    _cts.Cancel();
                    return;
                }
                long now = _clock.NowUs;
                await SendAsync(new PingMessage { T1 = now }, ct).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) when (ex is IOException or SocketException or ObjectDisposedException)
        {
            _cts.Cancel();
        }
    }

    // ---- Gửi ----------------------------------------------------------------------

    /// <summary>Gửi tin mã hoá (gán id, ts). An toàn đa luồng.</summary>
    public async Task SendAsync(TcpMessage message, CancellationToken ct = default)
    {
        if (_tcpAead is null || Volatile.Read(ref _closed) != 0) return;
        await _sendLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            message.Id = Interlocked.Increment(ref _nextId);
            message.Ts = _clock.NowUs;
            var frame = TcpFraming.BuildEncryptedFrame(_tcpAead, MessageCodec.Serialize(message));
            await _stream!.WriteAsync(frame, ct).ConfigureAwait(false);
            await _stream.FlushAsync(ct).ConfigureAwait(false);
        }
        finally
        {
            _sendLock.Release();
        }
    }

    /// <summary>Gửi, nuốt lỗi mạng (dùng cho thông báo không quan trọng).</summary>
    public async Task TrySendAsync(TcpMessage message)
    {
        try { await SendAsync(message, _cts.Token).ConfigureAwait(false); }
        catch (Exception ex) when (ex is IOException or SocketException or OperationCanceledException or ObjectDisposedException)
        {
            _log.Debug("Send {Type} failed: {Error}", message.Type, ex.Message);
        }
    }

    private async Task WriteRawAsync(byte[] frame, CancellationToken ct)
    {
        await _sendLock.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            await _stream!.WriteAsync(frame, ct).ConfigureAwait(false);
            await _stream.FlushAsync(ct).ConfigureAwait(false);
        }
        finally { _sendLock.Release(); }
    }

    /// <summary>Đóng phiên (gửi bye nếu có <paramref name="byeReason"/>).</summary>
    public Task CloseAsync(string byeReason) => CloseInternalAsync(byeReason);

    private async Task CloseInternalAsync(string? byeReason)
    {
        if (byeReason is not null && State == SessionState.Running && Volatile.Read(ref _closed) == 0)
        {
            _closeReason = byeReason;
            using var t = new CancellationTokenSource(TimeSpan.FromMilliseconds(500));
            try { await SendAsync(new ByeMessage { Reason = byeReason }, t.Token).ConfigureAwait(false); } catch { }
        }
        if (Interlocked.Exchange(ref _closed, 1) != 0) return;
        State = SessionState.Closed;
        try { _cts.Cancel(); } catch (ObjectDisposedException) { }
        try { _client.Close(); } catch { }
        _server.Unregister(this, _closeReason);
        _log.Information("Session closed: {Reason}", _closeReason);
        _tcpAead?.Dispose();
        _udpAead?.Dispose();
    }

    private static string Truncate(string s, int max) => s.Length <= max ? s : s[..max];

    /// <inheritdoc />
    public override string ToString() => $"{DeviceName} ({RemoteAddress}) {State}";
}
