using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using Serilog;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Protocol;

namespace TVTouch.Host.Core.Session;

/// <summary>Bộ đếm UDP (an toàn đa luồng).</summary>
public sealed class UdpCounters
{
    private long _received, _accepted, _authFailures, _malformed, _outOfOrder, _lost, _unknownSource;

    /// <summary>Datagram đã nhận.</summary>
    public long Received => Interlocked.Read(ref _received);
    /// <summary>Gói hợp lệ đã chuyển tiếp.</summary>
    public long Accepted => Interlocked.Read(ref _accepted);
    /// <summary>Giải mã thất bại.</summary>
    public long AuthFailures => Interlocked.Read(ref _authFailures);
    /// <summary>Sai định dạng.</summary>
    public long Malformed => Interlocked.Read(ref _malformed);
    /// <summary>seq cũ / trùng (chống phát lại).</summary>
    public long OutOfOrder => Interlocked.Read(ref _outOfOrder);
    /// <summary>Gói mất (theo khoảng trống seq).</summary>
    public long Lost => Interlocked.Read(ref _lost);
    /// <summary>Từ IP không có phiên.</summary>
    public long UnknownSource => Interlocked.Read(ref _unknownSource);
    /// <summary>Tỉ lệ mất gói.</summary>
    public double LossRate { get { long a = Accepted, l = Lost; return a + l == 0 ? 0 : (double)l / (a + l); } }

    internal void IncReceived() => Interlocked.Increment(ref _received);
    internal void IncAccepted() => Interlocked.Increment(ref _accepted);
    internal void IncAuth() => Interlocked.Increment(ref _authFailures);
    internal void IncMalformed() => Interlocked.Increment(ref _malformed);
    internal void IncOutOfOrder() => Interlocked.Increment(ref _outOfOrder);
    internal void AddLost(long n) => Interlocked.Add(ref _lost, n);
    internal void IncUnknown() => Interlocked.Increment(ref _unknownSource);

    /// <inheritdoc />
    public override string ToString() =>
        $"rx={Received} ok={Accepted} auth={AuthFailures} bad={Malformed} ooo={OutOfOrder} lost={Lost} unknown={UnknownSource}";
}

/// <summary>Phiên có thể nhận gói UDP.</summary>
public interface IUdpSessionTarget
{
    /// <summary>AEAD với udpKey.</summary>
    IAead UdpAead { get; }
    /// <summary>udpSalt (4 byte).</summary>
    ReadOnlySpan<byte> UdpSalt { get; }
    /// <summary>seq hợp lệ cuối cùng (0 lúc đầu).</summary>
    uint LastSeq { get; set; }
    /// <summary>Bộ đếm riêng phiên.</summary>
    UdpCounters Counters { get; }
    /// <summary>Gói hợp lệ.</summary>
    void OnTouchPacket(UdpTouchPacket packet);
}

/// <summary>
/// Nhận datagram chạm (cổng 47801, protocol.md §5), chọn phiên theo IP nguồn rồi thử giải mã (DECISIONS P8),
/// chống phát lại (seq ≤ lastSeq ⇒ bỏ), đếm lỗi. Không bao giờ ném vì dữ liệu hỏng.
/// </summary>
public sealed class UdpReceiver : IAsyncDisposable
{
    private static readonly ILogger Log = Serilog.Log.ForContext<UdpReceiver>();
    private readonly Func<IPAddress, IReadOnlyList<IUdpSessionTarget>> _resolver;
    private readonly Dictionary<IPAddress, (Socket Socket, CancellationTokenSource Cts, Task Loop)> _sockets = new();
    private readonly object _lock = new();

    /// <summary>Tạo bộ nhận. <paramref name="resolver"/> trả các phiên đang chạy có IP nguồn đã cho.</summary>
    public UdpReceiver(Func<IPAddress, IReadOnlyList<IUdpSessionTarget>> resolver) => _resolver = resolver;

    /// <summary>Bộ đếm toàn cục.</summary>
    public UdpCounters Counters { get; } = new();

    /// <summary>Cổng UDP thật trên địa chỉ <paramref name="local"/> (null nếu chưa bind).</summary>
    public int? PortFor(IPAddress local)
    {
        if (local.IsIPv4MappedToIPv6) local = local.MapToIPv4();
        lock (_lock)
        {
            if (_sockets.TryGetValue(local, out var s)) return ((IPEndPoint)s.Socket.LocalEndPoint!).Port;
            return _sockets.Values.Select(v => (int?)((IPEndPoint)v.Socket.LocalEndPoint!).Port).FirstOrDefault();
        }
    }

    /// <summary>Các địa chỉ đang bind.</summary>
    public IReadOnlyList<IPEndPoint> LocalEndpoints
    {
        get { lock (_lock) return _sockets.Values.Select(v => (IPEndPoint)v.Socket.LocalEndPoint!).ToList(); }
    }

    /// <summary>Bind trên <paramref name="address"/>:<paramref name="port"/> và bắt đầu nhận.</summary>
    public void Bind(IPAddress address, int port)
    {
        lock (_lock)
        {
            if (_sockets.ContainsKey(address)) return;
            var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            try
            {
                // DSCP 46 (EF) = TOS 0xB8, best-effort (spec 5.5). Không được hỗ trợ ở mọi HĐH.
                // Source: https://learn.microsoft.com/en-us/dotnet/api/system.net.sockets.socketoptionname
                socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.TypeOfService, 0xB8);
            }
            catch (Exception ex) when (ex is SocketException or PlatformNotSupportedException)
            {
                Log.Debug("DSCP/TOS not set: {Error}", ex.Message);
            }
            if (OperatingSystem.IsWindows())
            {
                try
                {
                    // SIO_UDP_CONNRESET: tắt lỗi WSAECONNRESET do ICMP port unreachable trên socket UDP.
                    // Source: https://learn.microsoft.com/en-us/windows/win32/winsock/winsock-ioctls#sio_udp_connreset-opcode-setting-i-t3
                    const int SIO_UDP_CONNRESET = unchecked((int)0x9800000C);
                    socket.IOControl(SIO_UDP_CONNRESET, [0, 0, 0, 0], null);
                }
                catch (Exception ex) { Log.Debug("SIO_UDP_CONNRESET failed: {Error}", ex.Message); }
            }
            socket.ReceiveBufferSize = 256 * 1024;
            socket.Bind(new IPEndPoint(address, port));
            var cts = new CancellationTokenSource();
            var loop = Task.Run(() => ReceiveLoopAsync(socket, cts.Token));
            _sockets[address] = (socket, cts, loop);
            Log.Information("UDP listening on {Endpoint}", socket.LocalEndPoint);
        }
    }

    /// <summary>Ngừng nhận trên một địa chỉ.</summary>
    public void Unbind(IPAddress address)
    {
        (Socket Socket, CancellationTokenSource Cts, Task Loop) s;
        lock (_lock)
        {
            if (!_sockets.Remove(address, out s)) return;
        }
        s.Cts.Cancel();
        s.Socket.Dispose();
        Log.Information("UDP stopped on {Address}", address);
    }

    /// <summary>Địa chỉ đang bind.</summary>
    public IReadOnlyList<IPAddress> BoundAddresses { get { lock (_lock) return _sockets.Keys.ToList(); } }

    private async Task ReceiveLoopAsync(Socket socket, CancellationToken ct)
    {
        var buffer = new byte[2048];
        EndPoint any = new IPEndPoint(IPAddress.Any, 0);
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var r = await socket.ReceiveFromAsync(buffer, SocketFlags.None, any, ct).ConfigureAwait(false);
                ProcessDatagram(buffer.AsSpan(0, r.ReceivedBytes), ((IPEndPoint)r.RemoteEndPoint).Address);
            }
            catch (OperationCanceledException) { break; }
            catch (ObjectDisposedException) { break; }
            catch (SocketException ex) when (ex.SocketErrorCode is SocketError.ConnectionReset or SocketError.MessageSize)
            {
                // Bỏ qua (ICMP, datagram quá lớn).
            }
            catch (Exception ex)
            {
                Log.Warning(ex, "UDP receive error");
                await Task.Delay(10, CancellationToken.None).ConfigureAwait(false);
            }
        }
    }

    /// <summary>
    /// Toàn bộ đường xử lý một datagram (công khai cho fuzz test). Không bao giờ ném.
    /// </summary>
    public void ProcessDatagram(ReadOnlySpan<byte> datagram, IPAddress source)
    {
        try
        {
            ProcessCore(datagram, source);
        }
        catch (Exception ex)
        {
            Counters.IncMalformed();
            Log.Error(ex, "Unexpected error processing datagram");
        }
    }

    private void ProcessCore(ReadOnlySpan<byte> datagram, IPAddress source)
    {
        Counters.IncReceived();
        if (source.IsIPv4MappedToIPv6) source = source.MapToIPv4();
        if (UdpDatagramCodec.PreValidate(datagram) != PacketRejectReason.None)
        {
            Counters.IncMalformed();
            return;
        }
        var targets = _resolver(source);
        if (targets.Count == 0)
        {
            Counters.IncUnknown();
            return;
        }
        foreach (var target in targets)
        {
            if (!UdpDatagramCodec.TryDecryptToPlain(datagram, target.UdpAead, target.UdpSalt, out var plain)) continue;
            target.Counters.IncReceived();
            var reason = UdpTouchPacket.TryDecode(plain, out var packet);
            if (reason != PacketRejectReason.None || packet is null)
            {
                Counters.IncMalformed();
                target.Counters.IncMalformed();
                return;
            }
            uint seq = packet.Seq;
            uint last = target.LastSeq;
            if (seq <= last)
            {
                Counters.IncOutOfOrder();
                target.Counters.IncOutOfOrder();
                return;
            }
            if (seq > last + 1)
            {
                long gap = (long)seq - last - 1;
                Counters.AddLost(gap);
                target.Counters.AddLost(gap);
            }
            target.LastSeq = seq;
            Counters.IncAccepted();
            target.Counters.IncAccepted();
            target.OnTouchPacket(packet);
            return;
        }
        Counters.IncAuth();
    }

    /// <summary>Đọc seq từ datagram (log).</summary>
    public static uint PeekSeq(ReadOnlySpan<byte> d) => d.Length >= 8 ? BinaryPrimitives.ReadUInt32LittleEndian(d[4..]) : 0;

    /// <inheritdoc />
    public async ValueTask DisposeAsync()
    {
        List<(Socket Socket, CancellationTokenSource Cts, Task Loop)> all;
        lock (_lock)
        {
            all = _sockets.Values.ToList();
            _sockets.Clear();
        }
        foreach (var s in all)
        {
            s.Cts.Cancel();
            s.Socket.Dispose();
            try { await s.Loop.ConfigureAwait(false); } catch { }
            s.Cts.Dispose();
        }
    }
}
