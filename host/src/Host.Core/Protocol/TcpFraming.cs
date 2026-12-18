using System.Buffers.Binary;
using System.Security.Cryptography;
using TVTouch.Host.Core.Crypto;

namespace TVTouch.Host.Core.Protocol;

/// <summary>Lỗi giao thức (khung quá lớn, đóng giữa chừng, giải mã sai...). Phiên sẽ đóng.</summary>
public sealed class ProtocolException : Exception
{
    /// <summary>Tạo lỗi.</summary>
    public ProtocolException(string message) : base(message) { }
}

/// <summary>
/// Khung TCP (protocol.md §3.1). Bản rõ: <c>u32be length ‖ JSON</c>. Mã hoá:
/// <c>u32be length ‖ nonce(12) ‖ ciphertext ‖ tag(16)</c>, AAD rỗng. length ≤ 1 048 576.
/// </summary>
public static class TcpFraming
{
    /// <summary>Dựng khung bản rõ.</summary>
    public static byte[] BuildPlainFrame(ReadOnlySpan<byte> json)
    {
        if (json.Length > ProtocolConstants.MaxFrameLength) throw new ArgumentException("Frame too large");
        var f = new byte[4 + json.Length];
        BinaryPrimitives.WriteUInt32BigEndian(f, (uint)json.Length);
        json.CopyTo(f.AsSpan(4));
        return f;
    }

    /// <summary>Dựng khung mã hoá. <paramref name="nonce"/> rỗng ⇒ sinh ngẫu nhiên 12 byte.</summary>
    public static byte[] BuildEncryptedFrame(IAead aead, ReadOnlySpan<byte> json, ReadOnlySpan<byte> nonce = default)
    {
        int len = ProtocolConstants.NonceLength + json.Length + ProtocolConstants.TagLength;
        if (len > ProtocolConstants.MaxFrameLength) throw new ArgumentException("Frame too large");
        var f = new byte[4 + len];
        BinaryPrimitives.WriteUInt32BigEndian(f, (uint)len);
        var n = f.AsSpan(4, ProtocolConstants.NonceLength);
        if (nonce.IsEmpty) RandomNumberGenerator.Fill(n);
        else if (nonce.Length != ProtocolConstants.NonceLength) throw new ArgumentException("Nonce must be 12 bytes");
        else nonce.CopyTo(n);
        aead.Encrypt(n, json,
            f.AsSpan(4 + ProtocolConstants.NonceLength, json.Length),
            f.AsSpan(4 + ProtocolConstants.NonceLength + json.Length, ProtocolConstants.TagLength),
            ReadOnlySpan<byte>.Empty);
        return f;
    }

    /// <summary>
    /// Đọc một khung, trả phần thân (sau 4 byte độ dài). Trả null nếu luồng đóng sạch trước byte đầu tiên.
    /// Ném <see cref="ProtocolException"/> nếu độ dài vượt giới hạn hoặc luồng đóng giữa khung.
    /// </summary>
    public static async Task<byte[]?> ReadFrameAsync(Stream stream, CancellationToken ct)
    {
        var header = new byte[4];
        int got = await ReadAtLeastAsync(stream, header, ct).ConfigureAwait(false);
        if (got == 0) return null;
        if (got < 4) throw new ProtocolException("Connection closed inside frame header");
        uint len = BinaryPrimitives.ReadUInt32BigEndian(header);
        if (len > ProtocolConstants.MaxFrameLength) throw new ProtocolException($"Frame length {len} exceeds limit");
        var body = new byte[len];
        if (len > 0 && await ReadAtLeastAsync(stream, body, ct).ConfigureAwait(false) < len)
            throw new ProtocolException("Connection closed inside frame body");
        return body;
    }

    /// <summary>Giải mã thân khung mã hoá. Trả false nếu ngắn hoặc tag sai.</summary>
    public static bool TryDecryptBody(IAead aead, ReadOnlySpan<byte> body, out byte[] json)
    {
        json = [];
        if (body.Length < ProtocolConstants.NonceLength + ProtocolConstants.TagLength) return false;
        int ctLen = body.Length - ProtocolConstants.NonceLength - ProtocolConstants.TagLength;
        var pt = new byte[ctLen];
        if (!aead.TryDecrypt(body[..ProtocolConstants.NonceLength],
                body.Slice(ProtocolConstants.NonceLength, ctLen),
                body.Slice(ProtocolConstants.NonceLength + ctLen),
                pt, ReadOnlySpan<byte>.Empty))
            return false;
        json = pt;
        return true;
    }

    private static async Task<int> ReadAtLeastAsync(Stream s, byte[] buffer, CancellationToken ct)
    {
        int total = 0;
        while (total < buffer.Length)
        {
            int n = await s.ReadAsync(buffer.AsMemory(total), ct).ConfigureAwait(false);
            if (n == 0) break;
            total += n;
        }
        return total;
    }
}
