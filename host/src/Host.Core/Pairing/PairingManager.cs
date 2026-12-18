using System.Security.Cryptography;
using Serilog;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Core.Pairing;

/// <summary>Giới hạn số lần sai trong cửa sổ trượt (mặc định 3 lần / 60 s, toàn Host).</summary>
public sealed class RateLimiter
{
    private readonly Queue<long> _failures = new();
    private readonly object _lock = new();

    /// <summary>Tạo.</summary>
    public RateLimiter(int maxFailures = 3, int windowMs = 60_000)
    {
        MaxFailures = maxFailures;
        WindowUs = windowMs * 1000L;
    }

    /// <summary>Số lần sai tối đa.</summary>
    public int MaxFailures { get; }
    /// <summary>Cửa sổ (µs).</summary>
    public long WindowUs { get; }

    /// <summary>Đã chạm giới hạn chưa (lần tiếp theo sẽ bị từ chối).</summary>
    public bool IsLimited(long nowUs)
    {
        lock (_lock)
        {
            Trim(nowUs);
            return _failures.Count >= MaxFailures;
        }
    }

    /// <summary>Ghi một lần sai.</summary>
    public void RecordFailure(long nowUs)
    {
        lock (_lock)
        {
            Trim(nowUs);
            _failures.Enqueue(nowUs);
        }
    }

    private void Trim(long now)
    {
        while (_failures.Count > 0 && now - _failures.Peek() >= WindowUs) _failures.Dequeue();
    }
}

/// <summary>
/// Quản lý ghép đôi (protocol.md §2): bí mật QR dùng một lần, mã 6 số (đổi sau mỗi lần dùng và mỗi 5 phút),
/// giới hạn 3 lần sai / 60 s toàn Host, hỏi người dùng "Cho phép iPhone «tên»...?" ở mode mã, thu hồi/đổi tên thiết bị.
/// Không bao giờ log bí mật hay mã.
/// </summary>
public sealed class PairingManager
{
    /// <summary>Thời hạn mã 6 số.</summary>
    public static readonly TimeSpan CodeLifetime = TimeSpan.FromMinutes(5);
    /// <summary>Thời gian chờ người dùng bấm Cho phép.</summary>
    public static readonly TimeSpan ApprovalTimeout = TimeSpan.FromSeconds(60);

    private static readonly ILogger Log = Serilog.Log.ForContext<PairingManager>();
    private readonly IClock _clock;
    private readonly object _lock = new();
    private byte[] _qrSecret = RandomNumberGenerator.GetBytes(32);
    private string _code = CodePairing.GenerateCode();
    private long _codeIssuedUs;

    /// <summary>Tạo.</summary>
    public PairingManager(string hostId, string hostName, PairedDeviceStore store, IClock clock, RateLimiter? limiter = null)
    {
        HostId = hostId;
        HostName = hostName;
        Store = store;
        _clock = clock;
        Limiter = limiter ?? new RateLimiter();
        _codeIssuedUs = clock.NowUs;
    }

    /// <summary>hostId.</summary>
    public string HostId { get; }
    /// <summary>Tên Host.</summary>
    public string HostName { get; set; }
    /// <summary>Kho thiết bị.</summary>
    public PairedDeviceStore Store { get; }
    /// <summary>Bộ giới hạn mã sai.</summary>
    public RateLimiter Limiter { get; }
    /// <summary>Có nhận ghép QR không.</summary>
    public bool QrOfferActive { get; set; } = true;
    /// <summary>Có nhận ghép mã 6 số không.</summary>
    public bool CodeOfferActive { get; set; } = true;
    /// <summary>Hỏi người dùng (mode mã). Null ⇒ luôn từ chối.</summary>
    public Func<string, CancellationToken, Task<bool>>? ApprovalCallback { get; set; }

    /// <summary>Lời mời ghép đổi (QR mới, mã mới) — giao diện vẽ lại.</summary>
    public event Action? OfferChanged;
    /// <summary>Thiết bị bị thu hồi (phiên của nó phải đóng).</summary>
    public event Action<string>? DeviceRevoked;

    /// <summary>Mã 6 số hiện tại (tự đổi khi quá 5 phút).</summary>
    public string CurrentCode
    {
        get
        {
            bool rotated = false;
            lock (_lock)
            {
                if (_clock.NowUs - _codeIssuedUs >= (long)CodeLifetime.TotalMicroseconds) { RotateCodeLocked(); rotated = true; }
                var c = _code;
                if (!rotated) return c;
            }
            OfferChanged?.Invoke();
            lock (_lock) return _code;
        }
    }

    /// <summary>Thời gian còn lại của mã.</summary>
    public TimeSpan CodeRemaining
    {
        get
        {
            lock (_lock)
                return TimeSpan.FromMicroseconds(Math.Max(0, (long)CodeLifetime.TotalMicroseconds - (_clock.NowUs - _codeIssuedUs)));
        }
    }

    /// <summary>Dựng URI QR cho địa chỉ <paramref name="ip"/>.</summary>
    public PairingUri BuildUri(string ip, int port)
    {
        lock (_lock) return new PairingUri(ip, port, HostId, (byte[])_qrSecret.Clone(), HostName);
    }

    /// <summary>Bí mật QR hiện tại (null nếu không có lời mời).</summary>
    public byte[]? GetQrSecret()
    {
        lock (_lock) return QrOfferActive ? (byte[])_qrSecret.Clone() : null;
    }

    /// <summary>Bắt đầu lượt ghép bằng mã: false nếu bị giới hạn (lần thứ 4 trong 60 s).</summary>
    public bool TryBeginCodeAttempt(out byte[] secret, out bool rateLimited)
    {
        secret = [];
        rateLimited = Limiter.IsLimited(_clock.NowUs);
        if (rateLimited)
        {
            Log.Warning("Code pairing rejected: rate limited");
            return false;
        }
        if (!CodeOfferActive) return false;
        secret = CodePairing.DeriveSecret(CurrentCode, HostId);
        return true;
    }

    /// <summary>Ghi một lần sai mã.</summary>
    public void RecordCodeFailure()
    {
        Limiter.RecordFailure(_clock.NowUs);
        Log.Warning("Code pairing failed (wrong key confirmation)");
    }

    /// <summary>Hỏi người dùng có cho phép không (hết giờ ⇒ từ chối).</summary>
    public async Task<bool> RequestApprovalAsync(string deviceName, CancellationToken ct)
    {
        var cb = ApprovalCallback;
        if (cb is null) return false;
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(ApprovalTimeout);
        try
        {
            return await cb(deviceName, cts.Token).WaitAsync(cts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            Log.Information("Pairing approval timed out or cancelled");
            return false;
        }
    }

    /// <summary>
    /// Kết thúc ghép: sinh bí mật 32 byte mới, lưu thiết bị, đổi bí mật QR hoặc mã đã dùng. Trả bí mật mới để gửi <c>pair_complete</c>.
    /// </summary>
    public byte[] CompletePairing(string deviceId, string deviceName, string mode)
    {
        var secret = RandomNumberGenerator.GetBytes(32);
        Store.Upsert(deviceId, deviceName, secret);
        ConsumeOffer(mode);
        return secret;
    }

    /// <summary>Đánh dấu lời mời đã dùng (QR một lần; mã đổi sau mỗi lần dùng).</summary>
    public void ConsumeOffer(string mode)
    {
        lock (_lock)
        {
            if (mode == "qr") _qrSecret = RandomNumberGenerator.GetBytes(32);
            else if (mode == "code") RotateCodeLocked();
        }
        Log.Information("Pairing offer rotated ({Mode})", mode);
        OfferChanged?.Invoke();
    }

    /// <summary>Đổi bí mật QR (nút "QR mới").</summary>
    public void RotateQr() => ConsumeOffer("qr");

    /// <summary>Đổi mã ngay.</summary>
    public void RotateCode() => ConsumeOffer("code");

    /// <summary>Thu hồi thiết bị.</summary>
    public bool Revoke(string deviceId)
    {
        bool ok = Store.Remove(deviceId);
        if (ok) DeviceRevoked?.Invoke(deviceId);
        return ok;
    }

    /// <summary>Đổi tên thiết bị.</summary>
    public bool Rename(string deviceId, string name) => Store.Rename(deviceId, name);

    private void RotateCodeLocked()
    {
        _code = CodePairing.GenerateCode();
        _codeIssuedUs = _clock.NowUs;
    }
}
