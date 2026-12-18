using System.Diagnostics;
using Serilog;
using TVTouch.Host.Core.Injection;

namespace TVTouch.Host.Injection.Windows;

/// <summary>
/// Gửi tổ hợp phím bằng SendInput. Mã phím ảo:
/// Source: https://learn.microsoft.com/en-us/windows/win32/inputdev/virtual-key-codes
/// </summary>
public sealed class WindowsKeyboard : IKeyboardInjector
{
    /// <inheritdoc />
    public string Name => "windows-sendinput-keyboard";

    /// <inheritdoc />
    public bool Initialize() => OperatingSystem.IsWindows();

    /// <inheritdoc />
    public void SendChord(KeyChord chord) => SendInputHelper.Send(BuildChord(chord));

    /// <summary>Dãy INPUT: nhấn phím bổ trợ → phím → nhả ngược lại.</summary>
    internal static INPUT[] BuildChord(KeyChord chord)
    {
        var mods = new List<(ushort Vk, bool Ext)>();
        if (chord.Modifiers.HasFlag(KeyModifiers.Ctrl)) mods.Add((0xA2, false));   // VK_LCONTROL
        if (chord.Modifiers.HasFlag(KeyModifiers.Alt)) mods.Add((0xA4, false));    // VK_LMENU
        if (chord.Modifiers.HasFlag(KeyModifiers.Shift)) mods.Add((0xA0, false));  // VK_LSHIFT
        if (chord.Modifiers.HasFlag(KeyModifiers.Meta)) mods.Add((0x5B, true));    // VK_LWIN (phím mở rộng)
        var list = new List<INPUT>();
        foreach (var m in mods) list.Add(SendInputHelper.Key(m.Vk, false, m.Ext));
        if (chord.Key != Key.None && VirtualKey(chord.Key) is { } vk)
        {
            list.Add(SendInputHelper.Key(vk.Vk, false, vk.Ext));
            list.Add(SendInputHelper.Key(vk.Vk, true, vk.Ext));
        }
        for (int i = mods.Count - 1; i >= 0; i--) list.Add(SendInputHelper.Key(mods[i].Vk, true, mods[i].Ext));
        return list.ToArray();
    }

    /// <summary>Key → (VK, extended).</summary>
    internal static (ushort Vk, bool Ext)? VirtualKey(Key key) => key switch
    {
        >= Key.A and <= Key.Z => ((ushort)(0x41 + (key - Key.A)), false),
        >= Key.D0 and <= Key.D9 => ((ushort)(0x30 + (key - Key.D0)), false),
        >= Key.F1 and <= Key.F12 => ((ushort)(0x70 + (key - Key.F1)), false),
        Key.Tab => (0x09, false),
        Key.Enter => (0x0D, false),
        Key.Escape => (0x1B, false),
        Key.Space => (0x20, false),
        Key.Backspace => (0x08, false),
        Key.Delete => (0x2E, true),
        Key.Up => (0x26, true),
        Key.Down => (0x28, true),
        Key.Left => (0x25, true),
        Key.Right => (0x27, true),
        Key.Home => (0x24, true),
        Key.End => (0x23, true),
        Key.PageUp => (0x21, true),
        Key.PageDown => (0x22, true),
        Key.Equal => (0xBB, false),  // VK_OEM_PLUS
        Key.Minus => (0xBD, false),  // VK_OEM_MINUS
        _ => null,
    };

    /// <inheritdoc />
    public void Dispose() { }
}

/// <summary>
/// Mở bàn phím ảo cảm ứng của Windows (TabTip.exe ở
/// <c>%CommonProgramFiles%\microsoft shared\ink\TabTip.exe</c>); nếu không có thì dùng On-Screen Keyboard <c>osk.exe</c>.
/// Lưu ý: trên Windows 10/11 TabTip có thể đã chạy mà không hiện — không có API công khai để buộc hiện
/// (chỉ có giao diện COM không tài liệu ITipInvocation); vì vậy dự phòng osk.exe.
/// </summary>
public static class WindowsVirtualKeyboard
{
    /// <summary>Đường dẫn TabTip.exe.</summary>
    public static string TabTipPath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonProgramFiles), "microsoft shared", "ink", "TabTip.exe");

    /// <summary>Hiện bàn phím ảo.</summary>
    public static bool Show()
    {
        if (!OperatingSystem.IsWindows()) return false;
        foreach (var exe in new[] { TabTipPath, Path.Combine(Environment.SystemDirectory, "osk.exe") })
        {
            try
            {
                if (!File.Exists(exe)) continue;
                Process.Start(new ProcessStartInfo(exe) { UseShellExecute = true });
                Log.Information("Virtual keyboard launched: {Exe}", exe);
                return true;
            }
            catch (Exception ex) { Log.Warning("Cannot launch {Exe}: {Error}", exe, ex.Message); }
        }
        return false;
    }
}
