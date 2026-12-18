using System.Buffers.Binary;

namespace TVTouch.Host.Core.Protocol;

/// <summary>Trạng thái một điểm trong gói UDP (protocol.md §5).</summary>
public enum TouchState : byte
{
    /// <summary>Lơ lửng.</summary>
    Hover = 0,
    /// <summary>Chạm xuống.</summary>
    Down = 1,
    /// <summary>Di chuyển.</summary>
    Move = 2,
    /// <summary>Nhấc lên.</summary>
    Up = 3,
}

/// <summary>Lý do bỏ một gói UDP (protocol.md §5, quy tắc bên nhận).</summary>
public enum PacketRejectReason
{
    /// <summary>Không lỗi.</summary>
    None = 0,
    /// <summary>Độ dài sai.</summary>
    Length,
    /// <summary>Magic sai.</summary>
    Magic,
    /// <summary>Version sai.</summary>
    Version,
    /// <summary>count không khớp độ dài hoặc &gt; 10.</summary>
    Count,
    /// <summary>state &gt; 3.</summary>
    State,
    /// <summary>id &gt; 9.</summary>
    Id,
    /// <summary>id trùng trong gói.</summary>
    Duplicate,
    /// <summary>Giải mã/xác thực thất bại.</summary>
    Auth,
}

/// <summary>Cờ gói UDP.</summary>
[Flags]
public enum PacketFlags : byte
{
    /// <summary>Không cờ.</summary>
    None = 0,
    /// <summary>bit0: Sensor tạm dừng.</summary>
    Paused = 1,
    /// <summary>bit1: đang hiệu chuẩn.</summary>
    Calibrating = 2,
    /// <summary>bit2: gói nhịp tim.</summary>
    Heartbeat = 4,
}

/// <summary>Một điểm chạm trong gói UDP (10 byte).</summary>
public readonly record struct TouchPoint(
    byte Id,
    TouchState State,
    ushort X,
    ushort Y,
    byte Confidence,
    byte HoverMm,
    ushort SizeMm10);

/// <summary>
/// Gói chạm UDP bản rõ (protocol.md §5). Bố cục little-endian:
/// magic u16 | version u8 | flags u8 | seq u32 | captureTimeUs u64 | count u8 | count × điểm 10 byte.
/// </summary>
public sealed class UdpTouchPacket
{
    /// <summary>Tạo gói.</summary>
    public UdpTouchPacket(PacketFlags flags, uint seq, ulong captureTimeUs, IReadOnlyList<TouchPoint> points)
    {
        Flags = flags;
        Seq = seq;
        CaptureTimeUs = captureTimeUs;
        Points = points ?? throw new ArgumentNullException(nameof(points));
    }

    /// <summary>Cờ thô.</summary>
    public PacketFlags Flags { get; }
    /// <summary>Số thứ tự gói (bắt đầu 1 mỗi phiên).</summary>
    public uint Seq { get; }
    /// <summary>Thời điểm chụp khung theo đồng hồ Sensor (µs).</summary>
    public ulong CaptureTimeUs { get; }
    /// <summary>Danh sách điểm (trạng thái đầy đủ).</summary>
    public IReadOnlyList<TouchPoint> Points { get; }

    /// <summary>Cờ tạm dừng.</summary>
    public bool Paused => (Flags & PacketFlags.Paused) != 0;
    /// <summary>Cờ đang hiệu chuẩn.</summary>
    public bool Calibrating => (Flags & PacketFlags.Calibrating) != 0;
    /// <summary>Cờ nhịp tim.</summary>
    public bool Heartbeat => (Flags & PacketFlags.Heartbeat) != 0;

    /// <summary>Độ dài bản rõ khi mã hoá gói này.</summary>
    public int EncodedLength => ProtocolConstants.UdpHeaderLength + ProtocolConstants.UdpPointLength * Points.Count;

    /// <summary>Ghi gói ra byte bản rõ. Ném nếu gói không hợp lệ.</summary>
    public byte[] Encode()
    {
        if (Points.Count > ProtocolConstants.UdpMaxPoints)
            throw new InvalidOperationException("Too many points");
        var buf = new byte[EncodedLength];
        var s = buf.AsSpan();
        BinaryPrimitives.WriteUInt16LittleEndian(s, ProtocolConstants.UdpMagic);
        s[2] = ProtocolConstants.Version;
        s[3] = (byte)Flags;
        BinaryPrimitives.WriteUInt32LittleEndian(s[4..], Seq);
        BinaryPrimitives.WriteUInt64LittleEndian(s[8..], CaptureTimeUs);
        s[16] = (byte)Points.Count;
        int off = ProtocolConstants.UdpHeaderLength;
        foreach (var p in Points)
        {
            s[off] = p.Id;
            s[off + 1] = (byte)p.State;
            BinaryPrimitives.WriteUInt16LittleEndian(s[(off + 2)..], p.X);
            BinaryPrimitives.WriteUInt16LittleEndian(s[(off + 4)..], p.Y);
            s[off + 6] = p.Confidence;
            s[off + 7] = p.HoverMm;
            BinaryPrimitives.WriteUInt16LittleEndian(s[(off + 8)..], p.SizeMm10);
            off += ProtocolConstants.UdpPointLength;
        }
        return buf;
    }

    /// <summary>
    /// Giải mã gói bản rõ với kiểm tra đầy đủ (§5 quy tắc 1 và 3). Không bao giờ ném.
    /// Thứ tự kiểm tra: độ dài → magic → version → count → (từng điểm: id, state, trùng).
    /// </summary>
    public static PacketRejectReason TryDecode(ReadOnlySpan<byte> data, out UdpTouchPacket? packet)
    {
        packet = null;
        if (data.Length < ProtocolConstants.UdpHeaderLength ||
            (data.Length - ProtocolConstants.UdpHeaderLength) % ProtocolConstants.UdpPointLength != 0)
            return PacketRejectReason.Length;
        if (BinaryPrimitives.ReadUInt16LittleEndian(data) != ProtocolConstants.UdpMagic)
            return PacketRejectReason.Magic;
        if (data[2] != ProtocolConstants.Version)
            return PacketRejectReason.Version;
        int count = data[16];
        int available = (data.Length - ProtocolConstants.UdpHeaderLength) / ProtocolConstants.UdpPointLength;
        if (count > ProtocolConstants.UdpMaxPoints || count != available)
            return PacketRejectReason.Count;

        var points = new TouchPoint[count];
        ushort seen = 0;
        int off = ProtocolConstants.UdpHeaderLength;
        for (int i = 0; i < count; i++, off += ProtocolConstants.UdpPointLength)
        {
            byte id = data[off];
            byte state = data[off + 1];
            if (id > ProtocolConstants.UdpMaxPointId) return PacketRejectReason.Id;
            if (state > (byte)TouchState.Up) return PacketRejectReason.State;
            if ((seen & (1 << id)) != 0) return PacketRejectReason.Duplicate;
            seen |= (ushort)(1 << id);
            points[i] = new TouchPoint(
                id,
                (TouchState)state,
                BinaryPrimitives.ReadUInt16LittleEndian(data[(off + 2)..]),
                BinaryPrimitives.ReadUInt16LittleEndian(data[(off + 4)..]),
                data[off + 6],
                data[off + 7],
                BinaryPrimitives.ReadUInt16LittleEndian(data[(off + 8)..]));
        }

        packet = new UdpTouchPacket(
            (PacketFlags)data[3],
            BinaryPrimitives.ReadUInt32LittleEndian(data[4..]),
            BinaryPrimitives.ReadUInt64LittleEndian(data[8..]),
            points);
        return PacketRejectReason.None;
    }

    /// <inheritdoc />
    public override string ToString() => $"seq={Seq} flags={Flags} n={Points.Count}";
}
