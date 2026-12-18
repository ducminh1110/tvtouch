using System.Diagnostics;
using System.Runtime.Versioning;
using Serilog;

namespace TVTouch.Host.App.Platform;

/// <summary>
/// Khởi động cùng máy (mặc định tắt):
/// Windows — khoá HKCU\Software\Microsoft\Windows\CurrentVersion\Run
/// (Source: https://learn.microsoft.com/en-us/windows/win32/setupapi/run-and-runonce-registry-keys);
/// macOS — LaunchAgent ~/Library/LaunchAgents/vn.tvtouch.host.plist
/// (Source: https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingLaunchdJobs.html);
/// Linux — ~/.config/autostart/tvtouch-host.desktop
/// (Source: https://specifications.freedesktop.org/autostart-spec/latest/).
/// </summary>
public static class Autostart
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "TVTouchHost";
    private const string MacLabel = "vn.tvtouch.host";

    /// <summary>Đường dẫn tệp thực thi hiện tại.</summary>
    public static string ExecutablePath => Environment.ProcessPath ?? Process.GetCurrentProcess().MainModule?.FileName ?? "TVTouchHost";

    private static string MacPlist => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "LaunchAgents", MacLabel + ".plist");

    private static string LinuxDesktopFile => Path.Combine(
        Environment.GetEnvironmentVariable("XDG_CONFIG_HOME") is { Length: > 0 } x ? x : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".config"),
        "autostart", "tvtouch-host.desktop");

    /// <summary>Bật/tắt.</summary>
    public static void Set(bool enabled)
    {
        try
        {
            if (OperatingSystem.IsWindows()) SetWindows(enabled);
            else if (OperatingSystem.IsMacOS()) SetFile(MacPlist, enabled, MacPlistContent());
            else if (OperatingSystem.IsLinux()) SetFile(LinuxDesktopFile, enabled, LinuxDesktopContent());
            Log.Information("Start with OS: {Enabled}", enabled);
        }
        catch (Exception ex) { Log.Warning(ex, "Cannot change autostart"); }
    }

    [SupportedOSPlatform("windows")]
    private static void SetWindows(bool enabled)
    {
        using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(RunKey, writable: true);
        if (enabled) key.SetValue(ValueName, $"\"{ExecutablePath}\" --minimized");
        else key.DeleteValue(ValueName, throwOnMissingValue: false);
    }

    private static void SetFile(string path, bool enabled, string content)
    {
        if (!enabled) { if (File.Exists(path)) File.Delete(path); return; }
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, content);
    }

    /// <summary>Nội dung LaunchAgent.</summary>
    public static string MacPlistContent() => $"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key><string>{MacLabel}</string>
          <key>ProgramArguments</key><array><string>{System.Security.SecurityElement.Escape(ExecutablePath)}</string><string>--minimized</string></array>
          <key>RunAtLoad</key><true/>
        </dict>
        </plist>
        """;

    /// <summary>Nội dung .desktop.</summary>
    public static string LinuxDesktopContent() => $"""
        [Desktop Entry]
        Type=Application
        Name=TVTouch Host
        Exec="{ExecutablePath}" --minimized
        X-GNOME-Autostart-enabled=true
        Terminal=false
        """;
}
