using System.Security.Cryptography;
using Org.BouncyCastle.Crypto;
using Org.BouncyCastle.Crypto.Parameters;
using BcChaCha = Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305;

namespace TVTouch.Host.Core.Crypto;

/// <summary>
/// ChaCha20-Poly1305 bằng BouncyCastle.Cryptography — dùng khi .NET không hỗ trợ (macOS, .NET 8).
/// Đầu ra BouncyCastle là <c>ciphertext ‖ tag</c>.
/// </summary>
// Source: https://github.com/bcgit/bc-csharp/blob/master/crypto/src/crypto/modes/ChaCha20Poly1305.cs
public sealed class BouncyChaCha : IAead
{
    private readonly byte[] _key;

    /// <summary>Tạo với khoá 32 byte.</summary>
    public BouncyChaCha(ReadOnlySpan<byte> key)
    {
        if (key.Length != 32) throw new ArgumentException("Key must be 32 bytes", nameof(key));
        _key = key.ToArray();
    }

    /// <inheritdoc />
    public string Name => "bouncycastle";

    /// <inheritdoc />
    public void Encrypt(ReadOnlySpan<byte> nonce, ReadOnlySpan<byte> plaintext, Span<byte> ciphertext, Span<byte> tag, ReadOnlySpan<byte> aad)
    {
        if (nonce.Length != 12) throw new ArgumentException("Nonce must be 12 bytes", nameof(nonce));
        if (tag.Length != 16) throw new ArgumentException("Tag must be 16 bytes", nameof(tag));
        var cipher = new BcChaCha();
        cipher.Init(true, new AeadParameters(new KeyParameter(_key), 128, nonce.ToArray(), aad.ToArray()));
        var output = new byte[plaintext.Length + 16];
        int n = cipher.ProcessBytes(plaintext.ToArray(), 0, plaintext.Length, output, 0);
        cipher.DoFinal(output, n);
        output.AsSpan(0, plaintext.Length).CopyTo(ciphertext);
        output.AsSpan(plaintext.Length, 16).CopyTo(tag);
    }

    /// <inheritdoc />
    public bool TryDecrypt(ReadOnlySpan<byte> nonce, ReadOnlySpan<byte> ciphertext, ReadOnlySpan<byte> tag, Span<byte> plaintext, ReadOnlySpan<byte> aad)
    {
        if (nonce.Length != 12 || tag.Length != 16 || plaintext.Length != ciphertext.Length) return false;
        try
        {
            var cipher = new BcChaCha();
            cipher.Init(false, new AeadParameters(new KeyParameter(_key), 128, nonce.ToArray(), aad.ToArray()));
            var input = new byte[ciphertext.Length + 16];
            ciphertext.CopyTo(input);
            tag.CopyTo(input.AsSpan(ciphertext.Length));
            var output = new byte[ciphertext.Length];
            int n = cipher.ProcessBytes(input, 0, input.Length, output, 0);
            cipher.DoFinal(output, n);
            output.CopyTo(plaintext);
            return true;
        }
        catch (InvalidCipherTextException)
        {
            plaintext.Clear();
            return false;
        }
    }

    /// <inheritdoc />
    public void Dispose() => CryptographicOperations.ZeroMemory(_key);
}
