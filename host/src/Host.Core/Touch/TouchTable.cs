using Serilog;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Protocol;

namespace TVTouch.Host.Core.Touch;

/// <summary>
/// Bảng điểm chạm của Host — biến chuỗi gói UDP (mỗi gói mang trạng thái đầy đủ) thành chuỗi sự kiện có thứ tự.
/// Quy tắc (protocol.md §5, spec 5.3/6.4/7.2):
/// <list type="bullet">
/// <item>Điểm đang giữ mà vắng trong gói ⇒ Up tại vị trí cuối.</item>
/// <item><c>paused</c> ⇒ nhả mọi điểm, bỏ danh sách điểm.</item>
/// <item>Không có gói hợp lệ trong <c>hostReleaseTimeoutMs</c> ⇒ nhả mọi điểm (qua <see cref="Tick"/>).</item>
/// <item>Đang giữ mà chưa có gói mới ⇒ phát lại Update mỗi <c>hostReupdateMs</c> tới mốc nhả.</item>
/// <item><c>up</c> lặp 3 gói ⇒ chỉ một Up; <c>move</c> cho id chưa down ⇒ sinh Down; <c>down</c> cho id đang down ⇒ Update.</item>
/// <item>Up luôn ở vị trí đã gửi trước đó (yêu cầu của InjectTouchInput).</item>
/// </list>
/// Không an toàn đa luồng: người gọi khoá (xem <see cref="Injection.InputPipeline"/>).
/// </summary>
public sealed class TouchTable
{
    private static readonly ILogger Log = Serilog.Log.ForContext<TouchTable>();

    private sealed class Contact
    {
        public ushort X, Y;
        public double Px, Py, SizePx, SizeMm;
        public byte Confidence, HoverMm;
    }

    private readonly Contact?[] _held = new Contact?[ProtocolConstants.UdpMaxPointId + 1];
    private readonly bool[] _hover = new bool[ProtocolConstants.UdpMaxPointId + 1];
    private long _lastPacketUs = long.MinValue;
    private long _lastEmitUs = long.MinValue;
    private ulong _lastCaptureUs;

    /// <summary>Tạo bảng.</summary>
    public TouchTable(int releaseTimeoutMs = 250, int reupdateMs = 16, CoordinateMapper? mapper = null)
    {
        ReleaseTimeoutMs = releaseTimeoutMs;
        ReupdateMs = reupdateMs;
        Mapper = mapper;
    }

    /// <summary>Thời gian tự nhả (ms).</summary>
    public int ReleaseTimeoutMs { get; set; }
    /// <summary>Chu kỳ phát lại Update (ms).</summary>
    public int ReupdateMs { get; set; }
    /// <summary>Bộ ánh xạ toạ độ; null ⇒ px = giá trị u16.</summary>
    public CoordinateMapper? Mapper { get; set; }

    /// <summary>Số điểm đang chạm.</summary>
    public int HeldCount => _held.Count(c => c is not null);
    /// <summary>Có điểm đang chạm hoặc lơ lửng.</summary>
    public bool HasActivity => HeldCount > 0 || _hover.Any(h => h);
    /// <summary>Thời điểm gói hợp lệ gần nhất (µs).</summary>
    public long LastPacketUs => _lastPacketUs;

    /// <summary>Xử lý một gói hợp lệ (đã qua kiểm tra seq). Trả các sự kiện theo thứ tự.</summary>
    public IReadOnlyList<TouchFrame> Process(UdpTouchPacket packet, long nowUs)
    {
        _lastPacketUs = nowUs;
        _lastCaptureUs = packet.CaptureTimeUs;
        var output = new List<TouchFrame>(packet.Points.Count + 2);

        if (packet.Paused)
        {
            ReleaseAllInto(output, "paused");
            Array.Clear(_hover);
            return output;
        }

        Span<bool> present = stackalloc bool[_held.Length];
        Span<bool> hoverInPacket = stackalloc bool[_held.Length];
        foreach (var p in packet.Points)
        {
            present[p.Id] = true;
            if (p.State == TouchState.Hover) hoverInPacket[p.Id] = true;
        }

        // 1) Điểm đang giữ mà vắng (hoặc chuyển sang lơ lửng) ⇒ Up tại vị trí cuối.
        for (byte id = 0; id < _held.Length; id++)
        {
            if (_held[id] is { } c && (!present[id] || hoverInPacket[id]))
            {
                output.Add(MakeFrame(id, TouchPhase.Up, c, packet.CaptureTimeUs, false));
                _held[id] = null;
            }
        }

        // 2) Từng điểm theo thứ tự trong gói.
        foreach (var p in packet.Points)
        {
            switch (p.State)
            {
                case TouchState.Down:
                case TouchState.Move:
                {
                    _hover[p.Id] = false;
                    var c = _held[p.Id];
                    bool isNew = c is null;
                    c ??= new Contact();
                    Fill(c, p);
                    _held[p.Id] = c;
                    output.Add(MakeFrame(p.Id, isNew ? TouchPhase.Down : TouchPhase.Update, c, packet.CaptureTimeUs, false));
                    break;
                }
                case TouchState.Up:
                {
                    _hover[p.Id] = false;
                    if (_held[p.Id] is { } c)
                    {
                        output.Add(MakeFrame(p.Id, TouchPhase.Up, c, packet.CaptureTimeUs, false));
                        _held[p.Id] = null;
                    }
                    // Up lặp lại cho id đã nhả ⇒ bỏ qua (khử trùng).
                    break;
                }
                case TouchState.Hover:
                {
                    var h = new Contact();
                    Fill(h, p);
                    _hover[p.Id] = true;
                    output.Add(MakeFrame(p.Id, TouchPhase.Hover, h, packet.CaptureTimeUs, false));
                    break;
                }
            }
        }

        // 3) Lơ lửng vắng mặt ⇒ xoá trạng thái lơ lửng.
        for (int id = 0; id < _hover.Length; id++)
            if (_hover[id] && !present[id]) _hover[id] = false;

        if (HeldCount > 0) _lastEmitUs = nowUs;
        return output;
    }

    /// <summary>
    /// Gọi định kỳ (vài ms). Hết <see cref="ReleaseTimeoutMs"/> kể từ gói cuối ⇒ nhả hết;
    /// nếu không, phát lại Update mỗi <see cref="ReupdateMs"/>.
    /// </summary>
    public IReadOnlyList<TouchFrame> Tick(long nowUs)
    {
        if (!HasActivity) return [];
        var output = new List<TouchFrame>();
        if (nowUs - _lastPacketUs >= ReleaseTimeoutMs * 1000L)
        {
            if (HeldCount > 0)
                Log.Information("No valid packet for {Ms} ms: releasing {Count} contact(s)", ReleaseTimeoutMs, HeldCount);
            ReleaseAllInto(output, "timeout");
            Array.Clear(_hover);
            return output;
        }
        if (HeldCount > 0 && nowUs - _lastEmitUs >= ReupdateMs * 1000L)
        {
            for (byte id = 0; id < _held.Length; id++)
                if (_held[id] is { } c) output.Add(MakeFrame(id, TouchPhase.Update, c, _lastCaptureUs, true));
            _lastEmitUs = nowUs;
        }
        return output;
    }

    /// <summary>Thời điểm cần gọi <see cref="Tick"/> tiếp theo (µs), hoặc null nếu không cần.</summary>
    public long? NextDeadlineUs()
    {
        if (!HasActivity) return null;
        long release = _lastPacketUs + ReleaseTimeoutMs * 1000L;
        if (HeldCount == 0) return release;
        return Math.Min(release, _lastEmitUs + ReupdateMs * 1000L);
    }

    /// <summary>Nhả mọi điểm đang giữ (mất kết nối, tắt nhận chạm, đổi màn...).</summary>
    public IReadOnlyList<TouchFrame> ReleaseAll(string reason)
    {
        var output = new List<TouchFrame>();
        ReleaseAllInto(output, reason);
        Array.Clear(_hover);
        return output;
    }

    private void ReleaseAllInto(List<TouchFrame> output, string reason)
    {
        int n = 0;
        for (byte id = 0; id < _held.Length; id++)
        {
            if (_held[id] is { } c)
            {
                output.Add(MakeFrame(id, TouchPhase.Up, c, _lastCaptureUs, true));
                _held[id] = null;
                n++;
            }
        }
        if (n > 0) Log.Debug("Released {Count} contact(s): {Reason}", n, reason);
    }

    private void Fill(Contact c, in TouchPoint p)
    {
        c.X = p.X;
        c.Y = p.Y;
        c.Confidence = p.Confidence;
        c.HoverMm = p.HoverMm;
        c.SizeMm = p.SizeMm10 == 0 ? CoordinateMapper.DefaultContactMm : p.SizeMm10 / 10.0;
        if (Mapper is { } m)
        {
            (c.Px, c.Py) = m.Map(p.X, p.Y);
            c.SizePx = m.ContactDiameterPx(p.SizeMm10);
        }
        else
        {
            c.Px = p.X;
            c.Py = p.Y;
            c.SizePx = c.SizeMm;
        }
    }

    private static TouchFrame MakeFrame(byte id, TouchPhase phase, Contact c, ulong capture, bool synthetic)
        => new(id, phase, c.X, c.Y, c.Px, c.Py, c.SizePx, c.SizeMm, c.Confidence, c.HoverMm, capture, synthetic);
}
