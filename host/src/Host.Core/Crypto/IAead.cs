namespace TVTouch.Host.Core.Crypto;

/// <summary>
/// AEAD ChaCha20-Poly1305 (RFC 8439) đã gắn khoá. Có hai cài đặt: <see cref="DotNetChaCha"/>
/// (System.Security.Cryptography, khi <c>ChaCha20Poly1305.IsSupported</c>) và <see cref="BouncyChaCha"/>
/// (BouncyCastle, dự phòng cho macOS). Thể hiện an toàn đa luồng.
/// </summary>
public interface IAead : IDisposable
{
    /// <summary>Tên cài đặt (để log).</summary>
    string Name { get; }

    /// <summary>Mã hoá. <paramref name="ciphertext"/> cùng độ dài <paramref name="plaintext"/>; tag 16 byte.</summary>
    void Encrypt(ReadOnlySpan<byte> nonce, ReadOnlySpan<byte> plaintext, Span<byte> ciphertext, Span<byte> tag, ReadOnlySpan<byte> aad);

    /// <summary>Giải mã và xác thực. Trả false nếu tag sai (không ném).</summary>
    bool TryDecrypt(ReadOnlySpan<byte> nonce, ReadOnlySpan<byte> ciphertext, ReadOnlySpan<byte> tag, Span<byte> plaintext, ReadOnlySpan<byte> aad);
}

/// <summary>Chọn cài đặt AEAD phù hợp nền tảng.</summary>
public static class AeadFactory
{
    /// <summary>Có dùng được ChaCha20Poly1305 của .NET không.</summary>
    public static bool DotNetSupported => System.Security.Cryptography.ChaCha20Poly1305.IsSupported;

    /// <summary>Tạo AEAD với khoá 32 byte; ưu tiên .NET, dự phòng BouncyCastle.</summary>
    public static IAead Create(ReadOnlySpan<byte> key, bool forceBouncyCastle = false)
        => !forceBouncyCastle && DotNetSupported ? new DotNetChaCha(key) : new BouncyChaCha(key);
}
