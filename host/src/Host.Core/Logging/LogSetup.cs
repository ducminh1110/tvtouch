using Serilog;
using Serilog.Core;
using Serilog.Events;
using Serilog.Formatting.Compact;

namespace TVTouch.Host.Core.Logging;

/// <summary>
/// Cấu hình Serilog: JSON có cấu trúc (CLEF), xoay vòng 10 MB × 5 tệp (spec 7.4).
/// Quy ước: KHÔNG bao giờ log bí mật ghép đôi, khoá phiên, mã 6 số hay URI ghép đôi đầy đủ (spec 7.3, 10.3.8).
/// </summary>
public static class LogSetup
{
    /// <summary>10 MB.</summary>
    public const long FileSizeLimitBytes = 10L * 1024 * 1024;
    /// <summary>Giữ 5 tệp.</summary>
    public const int RetainedFiles = 5;

    /// <summary>Công tắc mức log (đổi lúc chạy).</summary>
    public static readonly LoggingLevelSwitch LevelSwitch = new(LogEventLevel.Information);

    /// <summary>Tạo logger ghi vào <paramref name="logDir"/>/tvtouch-host.clef và đặt làm <see cref="Log.Logger"/>.</summary>
    // Source: https://github.com/serilog/serilog-sinks-file (fileSizeLimitBytes, rollOnFileSizeLimit, retainedFileCountLimit)
    public static Logger Configure(string logDir, bool debug = false)
    {
        Directory.CreateDirectory(logDir);
        if (debug) LevelSwitch.MinimumLevel = LogEventLevel.Debug;
        var logger = new LoggerConfiguration()
            .MinimumLevel.ControlledBy(LevelSwitch)
            .Enrich.WithProperty("App", "TVTouch.Host")
            .WriteTo.File(new CompactJsonFormatter(), Path.Combine(logDir, "tvtouch-host.clef"),
                fileSizeLimitBytes: FileSizeLimitBytes,
                rollOnFileSizeLimit: true,
                retainedFileCountLimit: RetainedFiles,
                shared: true,
                flushToDiskInterval: TimeSpan.FromSeconds(2))
            .CreateLogger();
        Log.Logger = logger;
        return logger;
    }
}
