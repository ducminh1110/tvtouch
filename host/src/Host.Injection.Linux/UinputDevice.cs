using System.Runtime.InteropServices;
using System.Text;
using Serilog;

namespace TVTouch.Host.Injection.Linux;

/// <summary>Mô tả trục tuyệt đối.</summary>
public readonly record struct AbsAxis(ushort Code, int Min, int Max, int Resolution = 0);

/// <summary>Cấu hình thiết bị uinput.</summary>
public sealed class UinputDeviceSpec
{
    public string Name { get; init; } = "TVTouch";
    public ushort Product { get; init; } = 1;
    public List<ushort> EvBits { get; } = [];
    public List<ushort> KeyBits { get; } = [];
    public List<ushort> RelBits { get; } = [];
    public List<AbsAxis> Axes { get; } = [];
    public List<ushort> Props { get; } = [];
}

/// <summary>
/// Thiết bị ảo /dev/uinput (kernel ≥ 4.5: UI_DEV_SETUP/UI_ABS_SETUP). Cần quyền ghi /dev/uinput —
/// cài quy tắc udev <c>60-tvtouch-uinput.rules</c> (xem installer/linux).
/// Source: https://www.kernel.org/doc/html/latest/input/uinput.html
/// </summary>
public sealed class UinputDevice : IDisposable
{
    /// <summary>Đường dẫn thiết bị.</summary>
    public const string DevicePath = "/dev/uinput";
    /// <summary>Mã nhà cung cấp ảo.</summary>
    public const ushort VendorId = 0x7476; // "tv"

    private int _fd = -1;
    private readonly object _lock = new();

    private UinputDevice() { }

    /// <summary>Có quyền ghi /dev/uinput không.</summary>
    public static bool IsAccessible()
    {
        if (!OperatingSystem.IsLinux()) return false;
        int fd = LibC.open(DevicePath, LibC.O_WRONLY | LibC.O_NONBLOCK);
        if (fd < 0) return false;
        LibC.close(fd);
        return true;
    }

    /// <summary>Tạo thiết bị; null nếu lỗi (log lý do).</summary>
    public static unsafe UinputDevice? Create(UinputDeviceSpec spec)
    {
        if (!OperatingSystem.IsLinux()) return null;
        int fd = LibC.open(DevicePath, LibC.O_WRONLY | LibC.O_NONBLOCK);
        if (fd < 0)
        {
            Log.Error("Cannot open {Path}: errno {Errno}. Install the udev rule (installer/linux/60-tvtouch-uinput.rules) and re-login.",
                DevicePath, Marshal.GetLastPInvokeError());
            return null;
        }
        try
        {
            foreach (var e in spec.EvBits) Check(LibC.ioctl(fd, LibC.UI_SET_EVBIT, e), "UI_SET_EVBIT");
            foreach (var k in spec.KeyBits) Check(LibC.ioctl(fd, LibC.UI_SET_KEYBIT, k), "UI_SET_KEYBIT");
            foreach (var r in spec.RelBits) Check(LibC.ioctl(fd, LibC.UI_SET_RELBIT, r), "UI_SET_RELBIT");
            foreach (var p in spec.Props) Check(LibC.ioctl(fd, LibC.UI_SET_PROPBIT, p), "UI_SET_PROPBIT");
            foreach (var a in spec.Axes)
            {
                Check(LibC.ioctl(fd, LibC.UI_SET_ABSBIT, a.Code), "UI_SET_ABSBIT");
                var abs = new UinputAbsSetup { code = a.Code, absinfo = new InputAbsInfo { minimum = a.Min, maximum = a.Max, resolution = a.Resolution } };
                Check(LibC.ioctl(fd, LibC.UI_ABS_SETUP, &abs), "UI_ABS_SETUP");
            }
            var setup = new UinputSetup { bustype = EvCodes.BUS_VIRTUAL, vendor = VendorId, product = spec.Product, version = 1 };
            var nameBytes = Encoding.UTF8.GetBytes(spec.Name);
            int n = Math.Min(nameBytes.Length, 79);
            for (int i = 0; i < n; i++) setup.name[i] = nameBytes[i];
            Check(LibC.ioctl(fd, LibC.UI_DEV_SETUP, &setup), "UI_DEV_SETUP");
            Check(LibC.ioctl(fd, LibC.UI_DEV_CREATE, 0), "UI_DEV_CREATE");
            Log.Information("uinput device created: {Name}", spec.Name);
            return new UinputDevice { _fd = fd };
        }
        catch (IOException ex)
        {
            Log.Error("uinput setup failed: {Error}", ex.Message);
            LibC.close(fd);
            return null;
        }
    }

    private static void Check(int rc, string what)
    {
        if (rc < 0) throw new IOException($"{what} failed: errno {Marshal.GetLastPInvokeError()}");
    }

    /// <summary>Ghi dãy sự kiện (một write).</summary>
    public unsafe void Write(IReadOnlyList<InputEvent> events)
    {
        if (events.Count == 0) return;
        var buf = InputEvent.Serialize(events);
        lock (_lock)
        {
            if (_fd < 0) return;
            fixed (byte* p = buf)
            {
                nint w = LibC.write(_fd, p, (nuint)buf.Length);
                if (w != buf.Length) Log.Debug("uinput write {W}/{Len} errno {Errno}", w, buf.Length, Marshal.GetLastPInvokeError());
            }
        }
    }

    /// <inheritdoc />
    public void Dispose()
    {
        lock (_lock)
        {
            if (_fd < 0) return;
            LibC.ioctl(_fd, LibC.UI_DEV_DESTROY, 0);
            LibC.close(_fd);
            _fd = -1;
        }
    }
}
