namespace TVTouch.Host.Core.Injection;

/// <summary>Nền tảng Host.</summary>
public enum HostPlatform
{
    /// <summary>Windows.</summary>
    Windows,
    /// <summary>macOS.</summary>
    MacOS,
    /// <summary>Linux.</summary>
    Linux,
}

/// <summary>Thông tin nền tảng và phím tắt mặc định theo HĐH.</summary>
public static class PlatformInfo
{
    /// <summary>Nền tảng hiện tại.</summary>
    public static HostPlatform Current =>
        OperatingSystem.IsWindows() ? HostPlatform.Windows :
        OperatingSystem.IsMacOS() ? HostPlatform.MacOS : HostPlatform.Linux;

    /// <summary>Tên <c>os</c> trong hello_ack / TXT mDNS.</summary>
    public static string OsName(HostPlatform p) => p switch
    {
        HostPlatform.Windows => "windows",
        HostPlatform.MacOS => "macos",
        _ => "linux",
    };

    /// <summary>Task View / Mission Control / Tổng quan (Windows: Win+Tab; macOS: Ctrl+Up; GNOME: Super).</summary>
    public static KeyChord TaskViewChord(HostPlatform p) => p switch
    {
        HostPlatform.Windows => KeyChord.Parse("Win+Tab"),
        HostPlatform.MacOS => KeyChord.Parse("Ctrl+Up"),
        _ => new KeyChord(KeyModifiers.Meta, Key.None),
    };

    /// <summary>Hiện desktop (Windows: Win+D; macOS: F11; GNOME/Ubuntu: Super+D).</summary>
    public static KeyChord ShowDesktopChord(HostPlatform p) => p switch
    {
        HostPlatform.MacOS => KeyChord.Parse("F11"),
        _ => KeyChord.Parse("Win+D"),
    };

    /// <summary>Phím bổ trợ cho zoom (macOS: Cmd, khác: Ctrl).</summary>
    public static KeyModifiers ZoomModifier(HostPlatform p) => p == HostPlatform.MacOS ? KeyModifiers.Meta : KeyModifiers.Ctrl;
}
