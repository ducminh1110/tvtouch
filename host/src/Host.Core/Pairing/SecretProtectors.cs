using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Serilog;
using TVTouch.Host.Core.Crypto;

namespace TVTouch.Host.Core.Pairing;

/// <summary>Bảo vệ bí mật ghép đôi khi lưu (spec 7.3: DPAPI / Keychain / tệp 600).</summary>
public interface ISecretProtector
{
    /// <summary>Tên cơ chế, ghi vào tệp.</summary>
    string Name { get; }
    /// <summary>Mã hoá.</summary>
    byte[] Protect(byte[] secret);
    /// <summary>Giải mã. Ném <see cref="CryptographicException"/> nếu sai.</summary>
    byte[] Unprotect(byte[] blob);
}

/// <summary>Chọn bộ bảo vệ theo nền tảng.</summary>
public static class SecretProtectorFactory
{
    /// <summary>Windows: DPAPI; macOS: Keychain (khoá chủ) + AEAD; Linux: tệp quyền 600.</summary>
    public static ISecretProtector CreateForCurrentPlatform()
    {
        if (OperatingSystem.IsWindows()) return new DpapiSecretProtector();
        if (OperatingSystem.IsMacOS()) return new KeychainSecretProtector();
        return new FilePermissionSecretProtector();
    }
}

/// <summary>
/// Linux: bí mật để nguyên trong tệp, tệp được đặt quyền 600 (chỉ chủ sở hữu đọc/ghi) bởi <see cref="PairedDeviceStore"/>.
/// </summary>
public sealed class FilePermissionSecretProtector : ISecretProtector
{
    /// <inheritdoc />
    public string Name => "file600";
    /// <inheritdoc />
    public byte[] Protect(byte[] secret) => (byte[])secret.Clone();
    /// <inheritdoc />
    public byte[] Unprotect(byte[] blob) => (byte[])blob.Clone();
}

/// <summary>Windows DPAPI (phạm vi người dùng) qua P/Invoke <c>CryptProtectData</c>/<c>CryptUnprotectData</c>.</summary>
// Source: https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata
// Source: https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptunprotectdata
public sealed class DpapiSecretProtector : ISecretProtector
{
    private const int CRYPTPROTECT_UI_FORBIDDEN = 0x1;
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("TVTouch.Host pairing v1");

    [StructLayout(LayoutKind.Sequential)]
    private struct DATA_BLOB
    {
        public int cbData;
        public IntPtr pbData;
    }

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptProtectData(ref DATA_BLOB pDataIn, string? szDataDescr, ref DATA_BLOB pOptionalEntropy,
        IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, out DATA_BLOB pDataOut);

    [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CryptUnprotectData(ref DATA_BLOB pDataIn, IntPtr ppszDataDescr, ref DATA_BLOB pOptionalEntropy,
        IntPtr pvReserved, IntPtr pPromptStruct, int dwFlags, out DATA_BLOB pDataOut);

    [DllImport("kernel32.dll")]
    private static extern IntPtr LocalFree(IntPtr hMem);

    /// <inheritdoc />
    public string Name => "dpapi";

    /// <inheritdoc />
    public byte[] Protect(byte[] secret) => Run(secret, protect: true);

    /// <inheritdoc />
    public byte[] Unprotect(byte[] blob) => Run(blob, protect: false);

    private static byte[] Run(byte[] input, bool protect)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("DPAPI requires Windows");
        var inHandle = GCHandle.Alloc(input, GCHandleType.Pinned);
        var entHandle = GCHandle.Alloc(Entropy, GCHandleType.Pinned);
        try
        {
            var inBlob = new DATA_BLOB { cbData = input.Length, pbData = inHandle.AddrOfPinnedObject() };
            var entBlob = new DATA_BLOB { cbData = Entropy.Length, pbData = entHandle.AddrOfPinnedObject() };
            bool ok = protect
                ? CryptProtectData(ref inBlob, "TVTouch", ref entBlob, IntPtr.Zero, IntPtr.Zero, CRYPTPROTECT_UI_FORBIDDEN, out var outBlob)
                : CryptUnprotectData(ref inBlob, IntPtr.Zero, ref entBlob, IntPtr.Zero, IntPtr.Zero, CRYPTPROTECT_UI_FORBIDDEN, out outBlob);
            if (!ok) throw new CryptographicException($"DPAPI failed (error {Marshal.GetLastWin32Error()})");
            try
            {
                var result = new byte[outBlob.cbData];
                Marshal.Copy(outBlob.pbData, result, 0, outBlob.cbData);
                return result;
            }
            finally
            {
                LocalFree(outBlob.pbData);
            }
        }
        finally
        {
            inHandle.Free();
            entHandle.Free();
        }
    }
}

/// <summary>
/// macOS: một khoá chủ 32 byte ngẫu nhiên nằm trong Keychain đăng nhập (generic password, dịch vụ <c>TVTouchHost</c>),
/// đọc/ghi bằng công cụ hệ thống <c>/usr/bin/security</c>. Bí mật thiết bị trong tệp được mã hoá ChaCha20-Poly1305 bằng khoá chủ.
/// Chọn CLI thay vì P/Invoke Security.framework để tránh dựng CFDictionary bằng tay; nhược điểm: khi tạo khoá chủ lần đầu,
/// giá trị nằm trên dòng lệnh của <c>security</c> trong chốc lát (chỉ người dùng hiện tại thấy được).
/// </summary>
// Source: security(1) man page — `security add-generic-password -s service -a account -w password -U`,
//         `security find-generic-password -s service -a account -w` (in mật khẩu ra stdout).
public sealed class KeychainSecretProtector : ISecretProtector
{
    private const string Service = "TVTouchHost";
    private const string Account = "pairing-master-key";
    private static readonly ILogger Log = Serilog.Log.ForContext<KeychainSecretProtector>();
    private byte[]? _masterKey;
    private readonly object _lock = new();

    /// <inheritdoc />
    public string Name => "keychain-aead";

    /// <inheritdoc />
    public byte[] Protect(byte[] secret)
    {
        using var aead = AeadFactory.Create(MasterKey());
        var blob = new byte[12 + secret.Length + 16];
        RandomNumberGenerator.Fill(blob.AsSpan(0, 12));
        aead.Encrypt(blob.AsSpan(0, 12), secret, blob.AsSpan(12, secret.Length), blob.AsSpan(12 + secret.Length), Encoding.UTF8.GetBytes(Service));
        return blob;
    }

    /// <inheritdoc />
    public byte[] Unprotect(byte[] blob)
    {
        if (blob.Length < 28) throw new CryptographicException("Blob too short");
        using var aead = AeadFactory.Create(MasterKey());
        var pt = new byte[blob.Length - 28];
        if (!aead.TryDecrypt(blob.AsSpan(0, 12), blob.AsSpan(12, pt.Length), blob.AsSpan(12 + pt.Length), pt, Encoding.UTF8.GetBytes(Service)))
            throw new CryptographicException("Keychain-protected secret could not be decrypted");
        return pt;
    }

    private byte[] MasterKey()
    {
        lock (_lock)
        {
            if (_masterKey is not null) return _masterKey;
            if (!OperatingSystem.IsMacOS()) throw new PlatformNotSupportedException("Keychain requires macOS");
            var (code, output) = RunSecurity("find-generic-password", "-s", Service, "-a", Account, "-w");
            if (code == 0 && output.Trim().Length == 64)
            {
                _masterKey = Convert.FromHexString(output.Trim());
                return _masterKey;
            }
            var key = RandomNumberGenerator.GetBytes(32);
            var (addCode, _) = RunSecurity("add-generic-password", "-s", Service, "-a", Account, "-w", Convert.ToHexString(key), "-U");
            if (addCode != 0) throw new CryptographicException($"security add-generic-password failed ({addCode})");
            Log.Information("Created pairing master key in Keychain");
            _masterKey = key;
            return key;
        }
    }

    private static (int Code, string Output) RunSecurity(params string[] args)
    {
        var psi = new ProcessStartInfo("/usr/bin/security") { RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false };
        foreach (var a in args) psi.ArgumentList.Add(a);
        using var p = Process.Start(psi) ?? throw new CryptographicException("Cannot start security");
        string output = p.StandardOutput.ReadToEnd();
        p.StandardError.ReadToEnd();
        p.WaitForExit(10_000);
        return (p.ExitCode, output);
    }
}
