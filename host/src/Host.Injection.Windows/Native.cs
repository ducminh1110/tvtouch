using System.Runtime.InteropServices;

namespace TVTouch.Host.Injection.Windows;

// Khai báo Win32 cho tiêm chạm / SendInput. Bố cục cấu trúc theo tài liệu chính thức:
// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-pointer_info
// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-pointer_touch_info
// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-input
// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-mouseinput
// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-keybdinput

/// <summary>POINT (LONG x, LONG y).</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct POINT
{
    public int x;
    public int y;
}

/// <summary>RECT (LONG left, top, right, bottom).</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct RECT
{
    public int left;
    public int top;
    public int right;
    public int bottom;
}

/// <summary>
/// POINTER_INFO. Trên x64: 4×u32 (16) + HANDLE (8) + HWND (8) + 4×POINT (32) + DWORD, UINT32, INT32, DWORD (16)
/// + UINT64 (8) + enum (4) + đệm 4 = 96 byte.
/// </summary>
[StructLayout(LayoutKind.Sequential)]
internal struct POINTER_INFO
{
    public uint pointerType;            // POINTER_INPUT_TYPE
    public uint pointerId;
    public uint frameId;
    public uint pointerFlags;           // POINTER_FLAGS
    public IntPtr sourceDevice;         // HANDLE
    public IntPtr hwndTarget;           // HWND
    public POINT ptPixelLocation;
    public POINT ptHimetricLocation;
    public POINT ptPixelLocationRaw;
    public POINT ptHimetricLocationRaw;
    public uint dwTime;
    public uint historyCount;
    public int InputData;
    public uint dwKeyStates;
    public ulong PerformanceCount;
    public int ButtonChangeType;        // POINTER_BUTTON_CHANGE_TYPE
}

/// <summary>POINTER_TOUCH_INFO = POINTER_INFO + touchFlags + touchMask + 2×RECT + orientation + pressure (144 byte x64).</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct POINTER_TOUCH_INFO
{
    public POINTER_INFO pointerInfo;
    public uint touchFlags;
    public uint touchMask;
    public RECT rcContact;
    public RECT rcContactRaw;
    public uint orientation;
    public uint pressure;
}

[StructLayout(LayoutKind.Sequential)]
internal struct MOUSEINPUT
{
    public int dx;
    public int dy;
    public int mouseData;
    public uint dwFlags;
    public uint time;
    public IntPtr dwExtraInfo;
}

[StructLayout(LayoutKind.Sequential)]
internal struct KEYBDINPUT
{
    public ushort wVk;
    public ushort wScan;
    public uint dwFlags;
    public uint time;
    public IntPtr dwExtraInfo;
}

[StructLayout(LayoutKind.Sequential)]
internal struct HARDWAREINPUT
{
    public uint uMsg;
    public ushort wParamL;
    public ushort wParamH;
}

[StructLayout(LayoutKind.Explicit)]
internal struct InputUnion
{
    [FieldOffset(0)] public MOUSEINPUT mi;
    [FieldOffset(0)] public KEYBDINPUT ki;
    [FieldOffset(0)] public HARDWAREINPUT hi;
}

/// <summary>INPUT: DWORD type + union (căn 8 trên x64 ⇒ 40 byte; 28 byte trên x86).</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct INPUT
{
    public uint type;
    public InputUnion U;
}

internal static class Win32
{
    // POINTER_INPUT_TYPE — Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ne-winuser-tagpointer_input_type
    public const uint PT_TOUCH = 0x00000002;

    // POINTER_FLAG_* — Source: https://learn.microsoft.com/en-us/windows/win32/inputmsg/pointer-flags-contants
    public const uint POINTER_FLAG_NONE = 0x00000000;
    public const uint POINTER_FLAG_NEW = 0x00000001;
    public const uint POINTER_FLAG_INRANGE = 0x00000002;
    public const uint POINTER_FLAG_INCONTACT = 0x00000004;
    public const uint POINTER_FLAG_PRIMARY = 0x00002000;
    public const uint POINTER_FLAG_CONFIDENCE = 0x00004000;
    public const uint POINTER_FLAG_CANCELED = 0x00008000;
    public const uint POINTER_FLAG_DOWN = 0x00010000;
    public const uint POINTER_FLAG_UPDATE = 0x00020000;
    public const uint POINTER_FLAG_UP = 0x00040000;

    // TOUCH_MASK_* / TOUCH_FLAGS — Source: https://learn.microsoft.com/en-us/windows/win32/inputmsg/touch-mask-constants
    public const uint TOUCH_FLAG_NONE = 0x00000000;
    public const uint TOUCH_MASK_NONE = 0x00000000;
    public const uint TOUCH_MASK_CONTACTAREA = 0x00000001;
    public const uint TOUCH_MASK_ORIENTATION = 0x00000002;
    public const uint TOUCH_MASK_PRESSURE = 0x00000004;

    // InitializeTouchInjection dwMode — Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-initializetouchinjection
    public const uint TOUCH_FEEDBACK_DEFAULT = 0x1;
    public const uint TOUCH_FEEDBACK_INDIRECT = 0x2;
    public const uint TOUCH_FEEDBACK_NONE = 0x3;

    // INPUT.type / MOUSEEVENTF_* / KEYEVENTF_* — Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-mouseinput
    public const uint INPUT_MOUSE = 0;
    public const uint INPUT_KEYBOARD = 1;
    public const uint MOUSEEVENTF_MOVE = 0x0001;
    public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    public const uint MOUSEEVENTF_LEFTUP = 0x0004;
    public const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    public const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    public const uint MOUSEEVENTF_WHEEL = 0x0800;
    public const uint MOUSEEVENTF_HWHEEL = 0x1000;
    public const uint MOUSEEVENTF_MOVE_NOCOALESCE = 0x2000;
    public const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
    public const uint MOUSEEVENTF_ABSOLUTE = 0x8000;
    public const int WHEEL_DELTA = 120;
    public const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    public const uint KEYEVENTF_KEYUP = 0x0002;

    // GetSystemMetrics — Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-getsystemmetrics
    public const int SM_XVIRTUALSCREEN = 76;
    public const int SM_YVIRTUALSCREEN = 77;
    public const int SM_CXVIRTUALSCREEN = 78;
    public const int SM_CYVIRTUALSCREEN = 79;

    public const int ERROR_INVALID_PARAMETER = 87;
    public const int ERROR_NOT_READY = 21;
    public const int ERROR_ACCESS_DENIED = 5;

    // Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-initializetouchinjection
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool InitializeTouchInjection(uint maxCount, uint dwMode);

    // Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-injecttouchinput
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    public static extern bool InjectTouchInput(uint count, [In] POINTER_TOUCH_INFO[] contacts);

    // Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-sendinput
    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint cInputs, [In] INPUT[] pInputs, int cbSize);

    [DllImport("user32.dll")]
    public static extern int GetSystemMetrics(int nIndex);

    // Source: https://learn.microsoft.com/en-us/windows/win32/api/timeapi/nf-timeapi-timebeginperiod
    [DllImport("winmm.dll")]
    public static extern uint timeBeginPeriod(uint uPeriod);

    [DllImport("winmm.dll")]
    public static extern uint timeEndPeriod(uint uPeriod);
}
