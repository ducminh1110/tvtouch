using System.Runtime.InteropServices;

namespace TVTouch.Host.Injection.Linux;

// Hằng số và cấu trúc của uinput / input-event-codes.
// Source: https://www.kernel.org/doc/html/latest/input/uinput.html
// Source: https://github.com/torvalds/linux/blob/master/include/uapi/linux/uinput.h
// Source: https://github.com/torvalds/linux/blob/master/include/uapi/linux/input-event-codes.h
// Source: https://www.kernel.org/doc/html/latest/input/multi-touch-protocol.html (giao thức type B)

/// <summary>Mã sự kiện Linux input.</summary>
public static class EvCodes
{
    public const ushort EV_SYN = 0x00, EV_KEY = 0x01, EV_REL = 0x02, EV_ABS = 0x03;
    public const ushort SYN_REPORT = 0;
    public const ushort BTN_LEFT = 0x110, BTN_RIGHT = 0x111, BTN_TOOL_FINGER = 0x145, BTN_TOUCH = 0x14a;
    public const ushort ABS_X = 0x00, ABS_Y = 0x01;
    public const ushort ABS_MT_SLOT = 0x2f, ABS_MT_TOUCH_MAJOR = 0x30, ABS_MT_POSITION_X = 0x35, ABS_MT_POSITION_Y = 0x36,
        ABS_MT_TRACKING_ID = 0x39, ABS_MT_PRESSURE = 0x3a;
    public const ushort REL_HWHEEL = 0x06, REL_WHEEL = 0x08, REL_WHEEL_HI_RES = 0x0b, REL_HWHEEL_HI_RES = 0x0c;
    public const ushort INPUT_PROP_POINTER = 0x00, INPUT_PROP_DIRECT = 0x01;
    public const ushort BUS_VIRTUAL = 0x06;

    // KEY_* (input-event-codes.h)
    public const ushort KEY_ESC = 1, KEY_1 = 2, KEY_0 = 11, KEY_MINUS = 12, KEY_EQUAL = 13, KEY_BACKSPACE = 14, KEY_TAB = 15,
        KEY_Q = 16, KEY_W = 17, KEY_E = 18, KEY_R = 19, KEY_T = 20, KEY_Y = 21, KEY_U = 22, KEY_I = 23, KEY_O = 24, KEY_P = 25,
        KEY_ENTER = 28, KEY_LEFTCTRL = 29, KEY_A = 30, KEY_S = 31, KEY_D = 32, KEY_F = 33, KEY_G = 34, KEY_H = 35, KEY_J = 36,
        KEY_K = 37, KEY_L = 38, KEY_LEFTSHIFT = 42, KEY_Z = 44, KEY_X = 45, KEY_C = 46, KEY_V = 47, KEY_B = 48, KEY_N = 49,
        KEY_M = 50, KEY_LEFTALT = 56, KEY_SPACE = 57, KEY_F1 = 59, KEY_F10 = 68, KEY_F11 = 87, KEY_F12 = 88,
        KEY_HOME = 102, KEY_UP = 103, KEY_PAGEUP = 104, KEY_LEFT = 105, KEY_RIGHT = 106, KEY_END = 107, KEY_DOWN = 108,
        KEY_PAGEDOWN = 109, KEY_DELETE = 111, KEY_LEFTMETA = 125;
}

/// <summary>struct input_absinfo (6 × s32).</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct InputAbsInfo
{
    public int value, minimum, maximum, fuzz, flat, resolution;
}

/// <summary>struct uinput_abs_setup { __u16 code; struct input_absinfo absinfo; } = 28 byte.</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct UinputAbsSetup
{
    public ushort code;
    public InputAbsInfo absinfo;
}

/// <summary>struct uinput_setup { struct input_id id; char name[80]; __u32 ff_effects_max; } = 92 byte.</summary>
[StructLayout(LayoutKind.Sequential)]
internal unsafe struct UinputSetup
{
    public ushort bustype, vendor, product, version;
    public fixed byte name[80];
    public uint ff_effects_max;
}

internal static class LibC
{
    public const int O_WRONLY = 0x1;
    public const int O_NONBLOCK = 0x800; // 04000 trên x86_64 và aarch64

    // ioctl: _IOW('U', nr, int) = 0x40045500 | nr ; _IO('U', nr) = 0x5500 | nr
    public const uint UI_DEV_CREATE = 0x5501, UI_DEV_DESTROY = 0x5502;
    public const uint UI_DEV_SETUP = 0x405c5503;   // _IOW('U', 3, struct uinput_setup) — 92 = 0x5c
    public const uint UI_ABS_SETUP = 0x401c5504;   // _IOW('U', 4, struct uinput_abs_setup) — 28 = 0x1c
    public const uint UI_SET_EVBIT = 0x40045564, UI_SET_KEYBIT = 0x40045565, UI_SET_RELBIT = 0x40045566,
        UI_SET_ABSBIT = 0x40045567, UI_SET_PROPBIT = 0x4004556e;

    [DllImport("libc", SetLastError = true, EntryPoint = "open")]
    public static extern int open([MarshalAs(UnmanagedType.LPUTF8Str)] string path, int flags);

    [DllImport("libc", SetLastError = true, EntryPoint = "close")]
    public static extern int close(int fd);

    [DllImport("libc", SetLastError = true, EntryPoint = "ioctl")]
    public static extern int ioctl(int fd, nuint request, nint arg);

    [DllImport("libc", SetLastError = true, EntryPoint = "ioctl")]
    public static extern unsafe int ioctl(int fd, nuint request, void* arg);

    [DllImport("libc", SetLastError = true, EntryPoint = "write")]
    public static extern unsafe nint write(int fd, void* buf, nuint count);
}
