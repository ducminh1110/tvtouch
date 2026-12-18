using System.Security.Cryptography;
using System.Text.Json;
using Serilog;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.Core.Pairing;

/// <summary>Thông tin thiết bị đã ghép (không kèm bí mật).</summary>
public sealed record PairedDeviceInfo(string DeviceId, string DeviceName, DateTimeOffset PairedAt, DateTimeOffset? LastSeen);

/// <summary>
/// Danh sách iPhone đã ghép (<c>deviceId → secret, deviceName, pairedAt</c>, protocol.md §2.3), lưu JSON;
/// bí mật được bảo vệ bằng <see cref="ISecretProtector"/>; trên Linux/macOS tệp đặt quyền 600.
/// <c>path</c> null ⇒ chỉ trong bộ nhớ (test). An toàn đa luồng.
/// </summary>
public sealed class PairedDeviceStore
{
    private static readonly ILogger Log = Serilog.Log.ForContext<PairedDeviceStore>();

    private sealed class Entry
    {
        public string DeviceId { get; set; } = "";
        public string DeviceName { get; set; } = "";
        public DateTimeOffset PairedAt { get; set; }
        public DateTimeOffset? LastSeen { get; set; }
        public string Secret { get; set; } = "";
    }

    private sealed class FileModel
    {
        public int Version { get; set; } = 1;
        public string Protection { get; set; } = "";
        public List<Entry> Devices { get; set; } = [];
    }

    private readonly string? _path;
    private readonly ISecretProtector _protector;
    private readonly List<Entry> _devices = new();
    private readonly object _lock = new();

    /// <summary>Tạo và nạp từ tệp (nếu có).</summary>
    public PairedDeviceStore(string? path, ISecretProtector protector)
    {
        _path = path;
        _protector = protector;
        Load();
    }

    /// <summary>Phát khi danh sách đổi.</summary>
    public event Action? Changed;

    /// <summary>Danh sách thiết bị.</summary>
    public IReadOnlyList<PairedDeviceInfo> List()
    {
        lock (_lock) return _devices.Select(e => new PairedDeviceInfo(e.DeviceId, e.DeviceName, e.PairedAt, e.LastSeen)).ToList();
    }

    /// <summary>Đã ghép chưa.</summary>
    public bool Contains(string deviceId)
    {
        lock (_lock) return _devices.Any(e => e.DeviceId == deviceId);
    }

    /// <summary>Lấy bí mật; false nếu không có hoặc không giải mã được.</summary>
    public bool TryGetSecret(string deviceId, out byte[] secret)
    {
        secret = [];
        Entry? e;
        lock (_lock) e = _devices.FirstOrDefault(d => d.DeviceId == deviceId);
        if (e is null) return false;
        try
        {
            secret = _protector.Unprotect(Convert.FromBase64String(e.Secret));
            return secret.Length == 32;
        }
        catch (Exception ex) when (ex is CryptographicException or FormatException or PlatformNotSupportedException)
        {
            Log.Warning("Stored secret for device {DeviceId} unreadable: {Error}", deviceId, ex.Message);
            return false;
        }
    }

    /// <summary>Thêm hoặc thay thiết bị.</summary>
    public void Upsert(string deviceId, string deviceName, byte[] secret)
    {
        var blob = Convert.ToBase64String(_protector.Protect(secret));
        lock (_lock)
        {
            _devices.RemoveAll(d => d.DeviceId == deviceId);
            _devices.Add(new Entry { DeviceId = deviceId, DeviceName = deviceName, PairedAt = DateTimeOffset.Now, LastSeen = DateTimeOffset.Now, Secret = blob });
            SaveLocked();
        }
        Log.Information("Device paired: {DeviceId} ({DeviceName})", deviceId, deviceName);
        Changed?.Invoke();
    }

    /// <summary>Thu hồi.</summary>
    public bool Remove(string deviceId)
    {
        bool removed;
        lock (_lock)
        {
            removed = _devices.RemoveAll(d => d.DeviceId == deviceId) > 0;
            if (removed) SaveLocked();
        }
        if (removed) { Log.Information("Device revoked: {DeviceId}", deviceId); Changed?.Invoke(); }
        return removed;
    }

    /// <summary>Đổi tên.</summary>
    public bool Rename(string deviceId, string newName)
    {
        bool ok;
        lock (_lock)
        {
            var e = _devices.FirstOrDefault(d => d.DeviceId == deviceId);
            ok = e is not null;
            if (e is not null) { e.DeviceName = newName; SaveLocked(); }
        }
        if (ok) Changed?.Invoke();
        return ok;
    }

    /// <summary>Cập nhật lần thấy cuối.</summary>
    public void MarkSeen(string deviceId)
    {
        lock (_lock)
        {
            var e = _devices.FirstOrDefault(d => d.DeviceId == deviceId);
            if (e is null) return;
            e.LastSeen = DateTimeOffset.Now;
            SaveLocked();
        }
        Changed?.Invoke();
    }

    private void Load()
    {
        if (_path is null || !File.Exists(_path)) return;
        try
        {
            var model = JsonSerializer.Deserialize<FileModel>(File.ReadAllText(_path), SettingsJson.Options);
            if (model is null) return;
            if (!string.IsNullOrEmpty(model.Protection) && model.Protection != _protector.Name)
                Log.Warning("Device store protection {Stored} differs from {Current}; secrets may be unreadable", model.Protection, _protector.Name);
            lock (_lock) _devices.AddRange(model.Devices.Where(d => !string.IsNullOrEmpty(d.DeviceId)));
            Log.Information("Loaded {Count} paired device(s)", _devices.Count);
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            Log.Error(ex, "Cannot read paired devices file");
        }
    }

    private void SaveLocked()
    {
        if (_path is null) return;
        try
        {
            var json = JsonSerializer.Serialize(new FileModel { Protection = _protector.Name, Devices = _devices }, SettingsJson.Options);
            SettingsJson.WriteAtomic(_path, json, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Log.Error(ex, "Cannot write paired devices file");
        }
    }
}
