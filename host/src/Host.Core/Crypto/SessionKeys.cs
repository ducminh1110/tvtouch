using System.Security.Cryptography;
using System.Text;

namespace TVTouch.Host.Core.Crypto;

/// <summary>
/// Khoá phiên dẫn xuất theo protocol.md §3.3:
/// <c>okm = HKDF-SHA256(ikm = secret, salt = nonceS ‖ nonceH, info = "tvtouch v1 session", L = 100)</c>;
/// tcpKey = okm[0..32), udpKey = okm[32..64), confirmKey = okm[64..96), udpSalt = okm[96..100).
/// </summary>
public sealed class SessionKeys
{
    /// <summary>Nhãn HKDF.</summary>
    public const string SessionInfo = "tvtouch v1 session";
    /// <summary>Độ dài okm.</summary>
    public const int OkmLength = 100;

    private SessionKeys(byte[] okm)
    {
        Okm = okm;
        TcpKey = okm[0..32];
        UdpKey = okm[32..64];
        ConfirmKey = okm[64..96];
        UdpSalt = okm[96..100];
    }

    /// <summary>Toàn bộ okm (chỉ dùng trong test).</summary>
    internal byte[] Okm { get; }
    /// <summary>Khoá khung TCP.</summary>
    public byte[] TcpKey { get; }
    /// <summary>Khoá gói UDP.</summary>
    public byte[] UdpKey { get; }
    /// <summary>Khoá HMAC cho key_confirm.</summary>
    public byte[] ConfirmKey { get; }
    /// <summary>Muối nonce UDP (4 byte).</summary>
    public byte[] UdpSalt { get; }

    /// <summary>Dẫn xuất khoá phiên.</summary>
    // Source: https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.hkdf.derivekey
    public static SessionKeys Derive(ReadOnlySpan<byte> pairingSecret, ReadOnlySpan<byte> nonceSensor, ReadOnlySpan<byte> nonceHost)
    {
        if (pairingSecret.Length != 32) throw new ArgumentException("Secret must be 32 bytes", nameof(pairingSecret));
        if (nonceSensor.Length != 16 || nonceHost.Length != 16) throw new ArgumentException("Nonces must be 16 bytes");
        Span<byte> salt = stackalloc byte[32];
        nonceSensor.CopyTo(salt);
        nonceHost.CopyTo(salt[16..]);
        var okm = new byte[OkmLength];
        HKDF.DeriveKey(HashAlgorithmName.SHA256, pairingSecret, okm, salt, Encoding.UTF8.GetBytes(SessionInfo));
        return new SessionKeys(okm);
    }

    /// <summary>Xoá khoá khỏi bộ nhớ.</summary>
    public void Clear()
    {
        CryptographicOperations.ZeroMemory(Okm);
        CryptographicOperations.ZeroMemory(TcpKey);
        CryptographicOperations.ZeroMemory(UdpKey);
        CryptographicOperations.ZeroMemory(ConfirmKey);
        CryptographicOperations.ZeroMemory(UdpSalt);
    }
}

/// <summary>Transcript và HMAC của <c>key_confirm</c> (protocol.md §3.2–3.3).</summary>
public static class KeyConfirm
{
    /// <summary>Tiền tố transcript.</summary>
    public const string Label = "tvtouch v1 confirm";

    /// <summary>
    /// <c>transcript(role) = "tvtouch v1 confirm" ‖ role ‖ nonceS ‖ nonceH ‖ UTF8(hostId) ‖ 0x00 ‖ UTF8(deviceId)</c>.
    /// </summary>
    public static byte[] Transcript(char role, ReadOnlySpan<byte> nonceSensor, ReadOnlySpan<byte> nonceHost, string hostId, string deviceId)
    {
        if (role is not ('S' or 'H')) throw new ArgumentException("Role must be S or H", nameof(role));
        var label = Encoding.UTF8.GetBytes(Label);
        var host = Encoding.UTF8.GetBytes(hostId);
        var dev = Encoding.UTF8.GetBytes(deviceId);
        var t = new byte[label.Length + 1 + nonceSensor.Length + nonceHost.Length + host.Length + 1 + dev.Length];
        int o = 0;
        label.CopyTo(t, o); o += label.Length;
        t[o++] = (byte)role;
        nonceSensor.CopyTo(t.AsSpan(o)); o += nonceSensor.Length;
        nonceHost.CopyTo(t.AsSpan(o)); o += nonceHost.Length;
        host.CopyTo(t, o); o += host.Length;
        t[o++] = 0;
        dev.CopyTo(t, o);
        return t;
    }

    /// <summary>HMAC-SHA256(confirmKey, transcript).</summary>
    public static byte[] ComputeMac(ReadOnlySpan<byte> confirmKey, ReadOnlySpan<byte> transcript)
        => HMACSHA256.HashData(confirmKey, transcript);

    /// <summary>So sánh MAC hằng thời gian.</summary>
    // Source: https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.cryptographicoperations.fixedtimeequals
    public static bool Verify(ReadOnlySpan<byte> confirmKey, ReadOnlySpan<byte> transcript, ReadOnlySpan<byte> mac)
    {
        Span<byte> expected = stackalloc byte[32];
        HMACSHA256.HashData(confirmKey, transcript, expected);
        return mac.Length == 32 && CryptographicOperations.FixedTimeEquals(expected, mac);
    }
}

/// <summary>Ghép đôi bằng mã 6 số (protocol.md §2.2).</summary>
public static class CodePairing
{
    /// <summary>Nhãn HKDF.</summary>
    public const string Info = "tvtouch v1 code pairing";

    /// <summary><c>HKDF-SHA256(ikm = UTF8(code), salt = UTF8(hostId), info = "tvtouch v1 code pairing", L = 32)</c>.</summary>
    public static byte[] DeriveSecret(string code, string hostId)
    {
        if (code is null || code.Length != 6 || !code.All(char.IsAsciiDigit))
            throw new ArgumentException("Code must be 6 ASCII digits", nameof(code));
        return HKDF.DeriveKey(HashAlgorithmName.SHA256, Encoding.UTF8.GetBytes(code), 32,
            Encoding.UTF8.GetBytes(hostId), Encoding.UTF8.GetBytes(Info));
    }

    /// <summary>Sinh mã 6 số ngẫu nhiên (CSPRNG).</summary>
    public static string GenerateCode() => RandomNumberGenerator.GetInt32(0, 1_000_000).ToString("D6");
}
