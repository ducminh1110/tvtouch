using System.Runtime.InteropServices;
using Serilog;

namespace TVTouch.Host.Injection.Windows;

/// <summary>Gói SendInput.</summary>
internal static class SendInputHelper
{
    /// <summary>Kích thước INPUT truyền cho cbSize.</summary>
    public static readonly int InputSize = Marshal.SizeOf<INPUT>();

    public static INPUT Mouse(int dx, int dy, int data, uint flags) => new()
    {
        type = Win32.INPUT_MOUSE,
        U = new InputUnion { mi = new MOUSEINPUT { dx = dx, dy = dy, mouseData = data, dwFlags = flags } },
    };

    public static INPUT Key(ushort vk, bool up, bool extended) => new()
    {
        type = Win32.INPUT_KEYBOARD,
        U = new InputUnion
        {
            ki = new KEYBDINPUT { wVk = vk, dwFlags = (up ? Win32.KEYEVENTF_KEYUP : 0) | (extended ? Win32.KEYEVENTF_EXTENDEDKEY : 0) },
        },
    };

    /// <summary>Gửi; log khi bị chặn (UIPI — cửa sổ đích chạy quyền cao hơn).</summary>
    public static void Send(params INPUT[] inputs)
    {
        if (!OperatingSystem.IsWindows() || inputs.Length == 0) return;
        uint n = Win32.SendInput((uint)inputs.Length, inputs, InputSize);
        if (n != inputs.Length)
            Log.Debug("SendInput inserted {N}/{Total} events (error {Err})", n, inputs.Length, Marshal.GetLastWin32Error());
    }
}
