using System.Runtime.InteropServices;
using Serilog;

namespace TVTouch.Host.App.Platform;

/// <summary>
/// Phím tắt toàn cục Ctrl+Alt+T (Windows) bằng RegisterHotKey trên một luồng có hàng đợi thông điệp riêng
/// (hWnd = NULL ⇒ WM_HOTKEY gửi vào hàng đợi của luồng).
/// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-registerhotkey
/// macOS/Linux: không có API toàn cục đơn giản không cần quyền thêm — dùng menu khay (ghi trong README).
/// </summary>
public sealed class GlobalHotkey : IDisposable
{
    private const uint MOD_ALT = 0x1, MOD_CONTROL = 0x2, MOD_NOREPEAT = 0x4000;
    private const uint WM_HOTKEY = 0x0312, WM_QUIT = 0x0012;
    private const int HotkeyId = 0x7454; // 'tT'

    [StructLayout(LayoutKind.Sequential)]
    private struct MSG
    {
        public IntPtr hwnd;
        public uint message;
        public UIntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public int ptX, ptY;
        public uint lPrivate;
    }

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")]
    private static extern int GetMessageW(out MSG msg, IntPtr hWnd, uint min, uint max);
    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool PostThreadMessageW(uint threadId, uint msg, UIntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    private readonly Thread? _thread;
    private uint _threadId;
    private readonly ManualResetEventSlim _ready = new();

    /// <summary>Đã đăng ký thành công.</summary>
    public bool Registered { get; private set; }

    /// <summary>Đăng ký Ctrl+Alt+T và gọi <paramref name="onPressed"/> (trên luồng riêng).</summary>
    public GlobalHotkey(Action onPressed)
    {
        if (!OperatingSystem.IsWindows()) return;
        _thread = new Thread(() =>
        {
            _threadId = GetCurrentThreadId();
            Registered = RegisterHotKey(IntPtr.Zero, HotkeyId, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'T');
            if (!Registered) Log.Warning("RegisterHotKey(Ctrl+Alt+T) failed: {Error}", Marshal.GetLastWin32Error());
            _ready.Set();
            if (!Registered) return;
            while (GetMessageW(out var msg, IntPtr.Zero, 0, 0) > 0)
            {
                if (msg.message == WM_HOTKEY && (int)msg.wParam.ToUInt32() == HotkeyId)
                {
                    try { onPressed(); } catch (Exception ex) { Log.Warning(ex, "Hotkey handler failed"); }
                }
            }
            UnregisterHotKey(IntPtr.Zero, HotkeyId);
        }) { IsBackground = true, Name = "TVTouch hotkey" };
        _thread.Start();
        _ready.Wait(TimeSpan.FromSeconds(2));
    }

    /// <inheritdoc />
    public void Dispose()
    {
        if (_thread is null || _threadId == 0) return;
        PostThreadMessageW(_threadId, WM_QUIT, UIntPtr.Zero, IntPtr.Zero);
        _thread.Join(TimeSpan.FromSeconds(1));
    }
}
