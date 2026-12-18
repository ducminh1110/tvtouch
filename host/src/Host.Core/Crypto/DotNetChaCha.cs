using System.Security.Cryptography;

namespace TVTouch.Host.Core.Crypto;

/// <summary>ChaCha20-Poly1305 dùng <see cref="ChaCha20Poly1305"/> của .NET (OpenSSL/CNG).</summary>
// Source: https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.chacha20poly1305
public sealed class DotNetChaCha : IAead
{
    private readonly ChaCha20Poly1305 _aead;
    private readonly object _lock = new();

    /// <summary>Tạo với khoá 32 byte.</summary>
    public DotNetChaCha(ReadOnlySpan<byte> key)
    {
        if (key.Length != 32) throw new ArgumentException("Key must be 32 bytes", nameof(key));
        _aead = new ChaCha20Poly1305(key);
    }

    /// <inheritdoc />
    public string Name => "dotnet";

    /// <inheritdoc />
    public void Encrypt(ReadOnlySpan<byte> nonce, ReadOnlySpan<byte> plaintext, Span<byte> ciphertext, Span<byte> tag, ReadOnlySpan<byte> aad)
    {
        lock (_lock) _aead.Encrypt(nonce, plaintext, ciphertext, tag, aad);
    }

    /// <inheritdoc />
    public bool TryDecrypt(ReadOnlySpan<byte> nonce, ReadOnlySpan<byte> ciphertext, ReadOnlySpan<byte> tag, Span<byte> plaintext, ReadOnlySpan<byte> aad)
    {
        if (nonce.Length != 12 || tag.Length != 16 || plaintext.Length != ciphertext.Length) return false;
        try
        {
            lock (_lock) _aead.Decrypt(nonce, ciphertext, tag, plaintext, aad);
            return true;
        }
        catch (CryptographicException)
        {
            plaintext.Clear();
            return false;
        }
    }

    /// <inheritdoc />
    public void Dispose() => _aead.Dispose();
}
