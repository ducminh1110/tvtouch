namespace TVTouch.Host.Core.Settings;

/// <summary>Thư mục cấu hình theo người dùng.</summary>
public static class ConfigPaths
{
    /// <summary>
    /// Windows: %APPDATA%\TVTouch; macOS: ~/Library/Application Support/TVTouch;
    /// Linux: $XDG_CONFIG_HOME/tvtouch hoặc ~/.config/tvtouch.
    /// Biến môi trường <c>TVTOUCH_CONFIG_DIR</c> ghi đè (dùng cho test/chạy di động).
    /// </summary>
    public static string ConfigDir
    {
        get
        {
            var overrideDir = Environment.GetEnvironmentVariable("TVTOUCH_CONFIG_DIR");
            if (!string.IsNullOrWhiteSpace(overrideDir)) return overrideDir;
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            if (OperatingSystem.IsWindows())
                return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "TVTouch");
            if (OperatingSystem.IsMacOS())
                return Path.Combine(home, "Library", "Application Support", "TVTouch");
            var xdg = Environment.GetEnvironmentVariable("XDG_CONFIG_HOME");
            return Path.Combine(string.IsNullOrWhiteSpace(xdg) ? Path.Combine(home, ".config") : xdg, "tvtouch");
        }
    }

    /// <summary>Tệp cài đặt.</summary>
    public static string SettingsFile => Path.Combine(ConfigDir, "settings.json");
    /// <summary>Tệp thiết bị đã ghép.</summary>
    public static string DevicesFile => Path.Combine(ConfigDir, "devices.json");
    /// <summary>Tệp bảng cử chỉ.</summary>
    public static string GesturesFile => Path.Combine(ConfigDir, "gestures.json");
    /// <summary>Thư mục log.</summary>
    public static string LogDir => Path.Combine(ConfigDir, "logs");
    /// <summary>Thư mục bản ghi phiên.</summary>
    public static string RecordingsDir => Path.Combine(ConfigDir, "recordings");
}
