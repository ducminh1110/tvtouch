using System.Diagnostics;
using Serilog;
using TVTouch.Host.Injection.Windows;

namespace TVTouch.Host.App.Platform;

/// <summary>
/// Mở bàn phím ảo của HĐH (spec 6.6): Windows — TabTip.exe (dự phòng osk.exe);
/// macOS — không có API công khai để bật Accessibility Keyboard, nên mở trang cài đặt Trợ năng › Bàn phím;
/// Linux — chạy <c>onboard</c> (dự phòng <c>florence</c>) nếu có.
/// </summary>
public static class VirtualKeyboard
{
    /// <summary>Hiện bàn phím.</summary>
    public static void Show()
    {
        try
        {
            if (OperatingSystem.IsWindows()) { WindowsVirtualKeyboard.Show(); return; }
            if (OperatingSystem.IsMacOS())
            {
                // Source: https://support.apple.com/guide/mac-help/use-the-accessibility-keyboard-mchlc74c1c9f/mac
                Process.Start(new ProcessStartInfo("open", "x-apple.systempreferences:com.apple.preference.universalaccess?Keyboard") { UseShellExecute = false });
                return;
            }
            foreach (var exe in new[] { "onboard", "florence" })
            {
                try { Process.Start(new ProcessStartInfo(exe) { UseShellExecute = false }); Log.Information("Started {Exe}", exe); return; }
                catch (System.ComponentModel.Win32Exception) { }
            }
            Log.Warning("No on-screen keyboard (onboard/florence) found");
        }
        catch (Exception ex) { Log.Warning(ex, "Cannot show virtual keyboard"); }
    }
}
