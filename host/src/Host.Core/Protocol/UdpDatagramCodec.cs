using System.Buffers.Binary;
using TVTouch.Host.Core.Crypto;

namespace TVTouch.Host.Core.Protocol;

/// <summary>
/// Mã hoá/giải mã datagram UDP (protocol.md §5):
/// aad = bytes[0..8); plaintext = bytes[8..17+10·count); nonce = udpSalt(4) ‖ u64le(seq);
/// datagram = aad ‖ ChaCha20-Poly1305(...) ‖ tag.
/// </summary>
public static class UdpDatagramCodec
{
    /// <summary>Dựng nonce 12 byte từ muối và seq.</summary>
    public static void BuildNonce(ReadOnlySpan<byte> udpSalt, uint seq, Span<byte> nonce)
    {
        if (udpSalt.Length != 4) throw new ArgumentException("Salt must be 4 bytes", nameof(udpSalt));
        udpSalt.CopyTo(nonce);
        BinaryPrimitives.WriteUInt64LittleEndian(nonce[4..], seq);
    }

    /// <summary>Mã hoá gói thành datagram.</summary>
    public static byte[] Seal(UdpTouchPacket packet, IAead aead, ReadOnlySpan<byte> udpSalt)
    {
        var plain = packet.Encode();
        var dgram = new byte[plain.Length + ProtocolConstants.TagLength];
        plain.AsSpan(0, ProtocolConstants.UdpAadLength).CopyTo(dgram);
        Span<byte> nonce = stackalloc byte[12];
        BuildNonce(udpSalt, packet.Seq, nonce);
        int bodyLen = plain.Length - ProtocolConstants.UdpAadLength;
        aead.Encrypt(nonce,
            plain.AsSpan(ProtocolConstants.UdpAadLength),
            dgram.AsSpan(ProtocolConstants.UdpAadLength, bodyLen),
            dgram.AsSpan(ProtocolConstants.UdpAadLength + bodyLen, ProtocolConstants.TagLength),
            plain.AsSpan(0, ProtocolConstants.UdpAadLength));
        return dgram;
    }

    /// <summary>Đọc seq (u32le ở offset 4) từ datagram.</summary>
    public static uint PeekSeqForTest(ReadOnlySpan<byte> datagram) => BinaryPrimitives.ReadUInt32LittleEndian(datagram[4..]);

    /// <summary>
    /// Kiểm tra sơ bộ trước giải mã (§5 quy tắc 1): độ dài 33..133, (len−33)%10 = 0, magic, version.
    /// </summary>
    public static PacketRejectReason PreValidate(ReadOnlySpan<byte> datagram)
    {
        if (datagram.Length < ProtocolConstants.UdpMinDatagram || datagram.Length > ProtocolConstants.UdpMaxDatagram ||
            (datagram.Length - ProtocolConstants.UdpMinDatagram) % ProtocolConstants.UdpPointLength != 0)
            return PacketRejectReason.Length;
        if (BinaryPrimitives.ReadUInt16LittleEndian(datagram) != ProtocolConstants.UdpMagic)
            return PacketRejectReason.Magic;
        if (datagram[2] != ProtocolConstants.Version)
            return PacketRejectReason.Version;
        return PacketRejectReason.None;
    }

    /// <summary>
    /// Giải mã và giải mã gói đầy đủ. Không bao giờ ném. <see cref="PacketRejectReason.Auth"/> khi tag sai.
    /// </summary>
    public static PacketRejectReason TryOpen(ReadOnlySpan<byte> datagram, IAead aead, ReadOnlySpan<byte> udpSalt, out UdpTouchPacket? packet)
    {
        packet = null;
        var pre = PreValidate(datagram);
        if (pre != PacketRejectReason.None) return pre;
        if (!TryDecryptToPlain(datagram, aead, udpSalt, out var plain)) return PacketRejectReason.Auth;
        return UdpTouchPacket.TryDecode(plain, out packet);
    }

    /// <summary>Giải mã datagram (đã qua <see cref="PreValidate"/>) ra bản rõ đầy đủ (gồm 8 byte AAD).</summary>
    public static bool TryDecryptToPlain(ReadOnlySpan<byte> datagram, IAead aead, ReadOnlySpan<byte> udpSalt, out byte[] plain)
    {
        plain = [];
        if (datagram.Length < ProtocolConstants.UdpMinDatagram) return false;
        uint seq = BinaryPrimitives.ReadUInt32LittleEndian(datagram[4..]);
        Span<byte> nonce = stackalloc byte[12];
        BuildNonce(udpSalt, seq, nonce);
        int bodyLen = datagram.Length - ProtocolConstants.UdpAadLength - ProtocolConstants.TagLength;
        var buf = new byte[ProtocolConstants.UdpAadLength + bodyLen];
        datagram[..ProtocolConstants.UdpAadLength].CopyTo(buf);
        if (!aead.TryDecrypt(nonce,
                datagram.Slice(ProtocolConstants.UdpAadLength, bodyLen),
                datagram.Slice(ProtocolConstants.UdpAadLength + bodyLen, ProtocolConstants.TagLength),
                buf.AsSpan(ProtocolConstants.UdpAadLength),
                datagram[..ProtocolConstants.UdpAadLength]))
            return false;
        plain = buf;
        return true;
    }
}
