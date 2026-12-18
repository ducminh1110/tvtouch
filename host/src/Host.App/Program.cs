using Avalonia;
using Serilog;
using TVTouch.Host.Core.Logging;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.App;

/// <summary>Điểm vào.</summary>
public static class Program
{
    /// <summary>Khởi động ẩn vào khay (tham số --minimized, dùng khi khởi động cùng máy).</summary>
    public static bool StartMinimized { get; private set; }

    /// <summary>Main.</summary>
    [STAThread]
    public static int Main(string[] args)
    {
        StartMinimized = args.Contains("--minimized");
        Log.Logger = LogSetup.Configure(ConfigPaths.LogDir, args.Contains("--debug"));
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Fatal(e.ExceptionObject as Exception, "Unhandled exception");
        TaskScheduler.UnobservedTaskException += (_, e) => { Log.Error(e.Exception, "Unobserved task exception"); e.SetObserved(); };

        // Một phiên bản duy nhất (cổng 47800 chỉ mở được một lần).
        using var mutex = new Mutex(true, "TVTouchHost.SingleInstance", out bool first);
        if (!first)
        {
            Log.Warning("Another TVTouch Host instance is running; exiting");
            return 1;
        }
        try
        {
            Log.Information("TVTouch Host {Version} starting on {Os}", typeof(Program).Assembly.GetName().Version, System.Runtime.InteropServices.RuntimeInformation.OSDescription);
            BuildAvaloniaApp().StartWithClassicDesktopLifetime(args, Avalonia.Controls.ShutdownMode.OnExplicitShutdown);
            return 0;
        }
        catch (Exception ex)
        {
            Log.Fatal(ex, "Fatal error");
            return 2;
        }
        finally
        {
            Log.CloseAndFlush();
        }
    }

    /// <summary>Cấu hình Avalonia (cũng dùng cho trình thiết kế).</summary>
    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect().LogToTrace();
}
