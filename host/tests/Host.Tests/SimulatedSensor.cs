using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Threading.Channels;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Tests;

/// <summary>Kết quả bắt tay của Sensor giả.</summary>
public sealed record HandshakeOutcome(bool Ok, string? ErrorCode, string? ByeReason, byte[]? NewSecret, HelloAckMessage? HelloAck, bool SawPairPending);

/// <summary>
/// Sensor tối thiểu viết độc lập với Host.Core.Session (chỉ dùng codec/crypto) để test đầu-cuối:
/// ghép QR/mã, bắt tay protocol.md §3.2, hello, gửi gói UDP mã hoá, trả lời ping.
/// </summary>
public sealed class SimulatedSensor : IAsyncDisposable
{
    /// <summary>Đồng hồ Sensor lệch so với Host (để kiểm tra ClockSync).</summary>
    public const long SensorClockSkewUs = 5_000_000;

    private TcpClient? _tcp;
    private NetworkStream? _stream;
    private IAead? _tcpAead, _udpAead;
    private byte[] _udpSalt = [];
    private long _nextId;
    private uint _seq;
    private UdpClient? _udp;
    private IPEndPoint? _udpTarget;
    private readonly Channel<WireMessage> _inbox = Channel.CreateUnbounded<WireMessage>();
    private Task? _reader;
    private readonly SemaphoreSlim _sendLock = new(1, 1);
    private int _pings;

    public string DeviceId { get; init; } = Guid.NewGuid().ToString().ToLowerInvariant();
    public string DeviceName { get; init; } = "iPhone của An";
    public string? HostId { get; private set; }
    public int PingsAnswered => Volatile.Read(ref _pings);
    public bool Closed { get; private set; }

    public async Task<HandshakeOutcome> ConnectAsync(IPEndPoint endpoint, string pairing, byte[] secret, CancellationToken ct = default)
    {
        _tcp = new TcpClient(AddressFamily.InterNetwork) { NoDelay = true };
        await _tcp.ConnectAsync(endpoint, ct);
        _stream = _tcp.GetStream();
        var nonceS = RandomNumberGenerator.GetBytes(16);
        await WriteAsync(TcpFraming.BuildPlainFrame(MessageCodec.Serialize(new SessionInitMessage
        {
            V = 1, DeviceId = DeviceId, DeviceName = DeviceName, Nonce = Base64Url.Encode(nonceS), Pairing = pairing,
        })), ct);

        byte[]? body;
        try { body = await TcpFraming.ReadFrameAsync(_stream, ct); }
        catch (IOException) { body = null; }
        if (body is null) return new(false, "eof", null, null, null, false);
        var first = MessageCodec.Parse(body);
        if (first is ErrorMessage err) return new(false, err.Code, null, null, null, false);
        var ack = (SessionInitAckMessage)first;
        HostId = ack.HostId;
        var nonceH = Base64Url.Decode(ack.Nonce);
        var keys = SessionKeys.Derive(secret, nonceS, nonceH);
        _tcpAead = AeadFactory.Create(keys.TcpKey);
        _udpAead = AeadFactory.Create(keys.UdpKey);
        _udpSalt = keys.UdpSalt.ToArray();

        var tS = KeyConfirm.Transcript('S', nonceS, nonceH, ack.HostId, DeviceId);
        await SendAsync(new KeyConfirmMessage { Mac = Base64Url.Encode(KeyConfirm.ComputeMac(keys.ConfirmKey, tS)) }, ct);

        var kc = await ReadEncryptedAsync(ct);
        if (kc is not KeyConfirmMessage hostKc) return new(false, kc is ErrorMessage e2 ? e2.Code : "no_key_confirm", (kc as ByeMessage)?.Reason, null, null, false);
        var tH = KeyConfirm.Transcript('H', nonceS, nonceH, ack.HostId, DeviceId);
        if (!KeyConfirm.Verify(keys.ConfirmKey, tH, Base64Url.Decode(hostKc.Mac))) return new(false, "bad_host_mac", null, null, null, false);

        byte[]? newSecret = null;
        bool pending = false;
        if (pairing != "known")
        {
            while (newSecret is null)
            {
                var m = await ReadEncryptedAsync(ct);
                switch (m)
                {
                    case PairPendingMessage: pending = true; break;
                    case PairCompleteMessage pc: newSecret = Base64Url.Decode(pc.Secret); break;
                    case ByeMessage bye: return new(false, null, bye.Reason, null, null, pending);
                    case ErrorMessage e: return new(false, e.Code, null, null, null, pending);
                    case null: return new(false, "eof", null, null, null, pending);
                }
            }
        }

        await SendAsync(new HelloMessage
        {
            Protocol = 1, Model = "iPhone14,5", AppVersion = "1.0.0 (1)", DeviceName = DeviceName,
            Capabilities = new SensorCapabilities { Lidar = false, MaxFps = 60, MaxTouches = 2 },
        }, ct);
        HelloAckMessage? helloAck = null;
        while (helloAck is null)
        {
            var m = await ReadEncryptedAsync(ct);
            if (m is null) return new(false, "eof", null, newSecret, null, pending);
            if (m is HelloAckMessage ha) helloAck = ha;
        }
        _udp = new UdpClient(new IPEndPoint(endpoint.Address, 0));
        _udpTarget = new IPEndPoint(endpoint.Address, helloAck.UdpPort);
        _reader = Task.Run(ReadLoopAsync);
        return new(true, null, null, newSecret, helloAck, pending);
    }

    private async Task ReadLoopAsync()
    {
        try
        {
            while (true)
            {
                var m = await ReadEncryptedAsync(CancellationToken.None);
                if (m is null) break;
                if (m is PingMessage ping)
                {
                    long now = SystemClock.Instance.NowUs + SensorClockSkewUs;
                    await SendAsync(new PongMessage { T1 = ping.T1, T2 = now, T3 = now });
                    Interlocked.Increment(ref _pings);
                    continue;
                }
                await _inbox.Writer.WriteAsync(m);
            }
        }
        catch { }
        finally { Closed = true; _inbox.Writer.TryComplete(); }
    }

    /// <summary>Chờ tin loại <typeparamref name="T"/>.</summary>
    public async Task<T> ExpectAsync<T>(TimeSpan timeout) where T : WireMessage
    {
        using var cts = new CancellationTokenSource(timeout);
        while (true)
        {
            var m = await _inbox.Reader.ReadAsync(cts.Token);
            if (m is T t) return t;
        }
    }

    /// <summary>Chờ tới khi Host đóng kết nối.</summary>
    public async Task<bool> WaitClosedAsync(TimeSpan timeout)
    {
        using var cts = new CancellationTokenSource(timeout);
        try
        {
            while (await _inbox.Reader.WaitToReadAsync(cts.Token)) _inbox.Reader.TryRead(out _);
            return true;
        }
        catch (OperationCanceledException) { return false; }
    }

    public Task SendTouchAsync(params TouchPoint[] points) => SendPacketAsync(PacketFlags.None, points);

    public async Task SendPacketAsync(PacketFlags flags, params TouchPoint[] points)
    {
        var capture = (ulong)(SystemClock.Instance.NowUs + SensorClockSkewUs - 30_000); // chụp trước 30 ms
        var dgram = UdpDatagramCodec.Seal(new UdpTouchPacket(flags, ++_seq, capture, points), _udpAead!, _udpSalt);
        await _udp!.SendAsync(dgram, _udpTarget!);
    }

    /// <summary>Gửi lại một datagram với seq cụ thể (test chống phát lại).</summary>
    public byte[] SealWithSeq(uint seq, params TouchPoint[] points)
        => UdpDatagramCodec.Seal(new UdpTouchPacket(PacketFlags.None, seq, 0, points), _udpAead!, _udpSalt);

    public Task SendRawUdpAsync(byte[] data) => _udp!.SendAsync(data, _udpTarget!).AsTask();

    public async Task SendAsync(TcpMessage m, CancellationToken ct = default)
    {
        m.Id = Interlocked.Increment(ref _nextId);
        m.Ts = SystemClock.Instance.NowUs + SensorClockSkewUs;
        await WriteAsync(TcpFraming.BuildEncryptedFrame(_tcpAead!, MessageCodec.Serialize(m)), ct);
    }

    private async Task WriteAsync(byte[] frame, CancellationToken ct)
    {
        await _sendLock.WaitAsync(ct);
        try { await _stream!.WriteAsync(frame, ct); }
        finally { _sendLock.Release(); }
    }

    private async Task<WireMessage?> ReadEncryptedAsync(CancellationToken ct)
    {
        try
        {
            var body = await TcpFraming.ReadFrameAsync(_stream!, ct);
            if (body is null) return null;
            if (!TcpFraming.TryDecryptBody(_tcpAead!, body, out var json))
            {
                // Host có thể gửi error bản rõ trước khi có khoá.
                try { return MessageCodec.Parse(body); } catch { return null; }
            }
            return MessageCodec.Parse(json);
        }
        catch (IOException) { return null; }
        catch (ObjectDisposedException) { return null; }
        catch (ProtocolException) { return null; }
    }

    /// <summary>Đóng đột ngột (không gửi bye) — giả lập app bị kill.</summary>
    public void Kill()
    {
        try { if (_tcp is not null) _tcp.Client.LingerState = new LingerOption(true, 0); } catch { }
        _tcp?.Dispose();
        _udp?.Dispose();
    }

    public async ValueTask DisposeAsync()
    {
        Kill();
        if (_reader is not null) { try { await _reader; } catch { } }
        _tcpAead?.Dispose();
        _udpAead?.Dispose();
    }
}
