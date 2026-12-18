using System.Diagnostics;
using Serilog;
using TVTouch.Host.Core.Injection;

namespace TVTouch.Host.Core.Gestures;

/// <summary>Chạy tiến trình/mở URL (thay được trong test).</summary>
public interface IProcessLauncher
{
    /// <summary>Mở app.</summary>
    void Launch(string path, string? args);
    /// <summary>Mở URL bằng trình duyệt mặc định.</summary>
    void OpenUrl(string url);
    /// <summary>Chạy lệnh shell.</summary>
    void RunShell(string command);
}

/// <summary>Cài đặt thật bằng <see cref="Process"/>.</summary>
public sealed class ProcessLauncher : IProcessLauncher
{
    /// <inheritdoc />
    public void Launch(string path, string? args)
    {
        var psi = new ProcessStartInfo(path) { UseShellExecute = OperatingSystem.IsWindows() };
        if (!string.IsNullOrWhiteSpace(args)) psi.Arguments = args;
        if (OperatingSystem.IsMacOS() && path.EndsWith(".app", StringComparison.OrdinalIgnoreCase))
        {
            psi = new ProcessStartInfo("open") { UseShellExecute = false };
            psi.ArgumentList.Add("-a");
            psi.ArgumentList.Add(path);
            if (!string.IsNullOrWhiteSpace(args)) { psi.ArgumentList.Add("--args"); psi.ArgumentList.Add(args); }
        }
        Process.Start(psi)?.Dispose();
    }

    /// <inheritdoc />
    public void OpenUrl(string url)
    {
        ProcessStartInfo psi;
        if (OperatingSystem.IsWindows()) psi = new ProcessStartInfo(url) { UseShellExecute = true };
        else
        {
            psi = new ProcessStartInfo(OperatingSystem.IsMacOS() ? "open" : "xdg-open") { UseShellExecute = false };
            psi.ArgumentList.Add(url);
        }
        Process.Start(psi)?.Dispose();
    }

    /// <inheritdoc />
    public void RunShell(string command)
    {
        ProcessStartInfo psi = OperatingSystem.IsWindows()
            ? new ProcessStartInfo("cmd.exe") { UseShellExecute = false, CreateNoWindow = true }
            : new ProcessStartInfo("/bin/sh") { UseShellExecute = false };
        psi.ArgumentList.Add(OperatingSystem.IsWindows() ? "/c" : "-c");
        psi.ArgumentList.Add(command);
        Process.Start(psi)?.Dispose();
    }
}

/// <summary>Xử lý hành động tích hợp cần giao diện (lớp phủ, chuột phải...).</summary>
public interface IBuiltInActionHandler
{
    /// <summary>Thực hiện; trả false nếu không xử lý.</summary>
    bool Execute(BuiltInAction action, RecognizedGesture gesture);
}

/// <summary>
/// Thực thi hành động của cử chỉ. Chỉ được gọi từ bộ nhận dạng cử chỉ phía Host —
/// không tin TCP nào ánh xạ tới đây (spec 7.3: Sensor không thể yêu cầu Host chạy lệnh).
/// </summary>
public sealed class GestureActionExecutor
{
    private static readonly ILogger Log = Serilog.Log.ForContext<GestureActionExecutor>();
    private readonly IKeyboardInjector? _keyboard;
    private readonly IProcessLauncher _launcher;
    private readonly HostPlatform _platform;

    /// <summary>Tạo.</summary>
    public GestureActionExecutor(IKeyboardInjector? keyboard, IProcessLauncher launcher, HostPlatform platform, IBuiltInActionHandler? builtIns = null)
    {
        _keyboard = keyboard;
        _launcher = launcher;
        _platform = platform;
        BuiltIns = builtIns;
    }

    /// <summary>Bộ xử lý hành động tích hợp (đặt sau khi giao diện sẵn sàng).</summary>
    public IBuiltInActionHandler? BuiltIns { get; set; }

    /// <summary>Thực hiện; không bao giờ ném.</summary>
    public void Execute(GestureAction action, RecognizedGesture gesture)
    {
        try
        {
            Log.Information("Executing gesture {Gesture} -> {Type}", gesture.Kind, action.Type);
            switch (action.Type)
            {
                case GestureActionType.Hotkey:
                    if (KeyChord.TryParse(action.Keys, out var chord)) _keyboard?.SendChord(chord!);
                    else Log.Warning("Invalid hotkey in gesture map");
                    break;
                case GestureActionType.LaunchApp:
                    if (!string.IsNullOrWhiteSpace(action.Path)) _launcher.Launch(action.Path, action.Args);
                    break;
                case GestureActionType.OpenUrl:
                    if (IsSafeUrl(action.Url)) _launcher.OpenUrl(action.Url!);
                    else Log.Warning("Refusing to open non-http(s) URL");
                    break;
                case GestureActionType.RunCommand:
                    if (!string.IsNullOrWhiteSpace(action.Command)) _launcher.RunShell(action.Command);
                    break;
                case GestureActionType.BuiltIn when action.BuiltIn is { } b:
                    ExecuteBuiltIn(b, gesture);
                    break;
            }
        }
        catch (Exception ex)
        {
            Log.Error(ex, "Gesture action failed: {Gesture}", gesture.Kind);
        }
    }

    private void ExecuteBuiltIn(BuiltInAction b, RecognizedGesture g)
    {
        if (BuiltIns?.Execute(b, g) == true) return;
        switch (b)
        {
            case BuiltInAction.TaskView: _keyboard?.SendChord(PlatformInfo.TaskViewChord(_platform)); break;
            case BuiltInAction.ShowDesktop: _keyboard?.SendChord(PlatformInfo.ShowDesktopChord(_platform)); break;
            default: Log.Debug("Built-in action {Action} has no handler", b); break;
        }
    }

    /// <summary>Chỉ cho phép http/https.</summary>
    public static bool IsSafeUrl(string? url)
        => Uri.TryCreate(url, UriKind.Absolute, out var u) && (u.Scheme == Uri.UriSchemeHttp || u.Scheme == Uri.UriSchemeHttps);
}
