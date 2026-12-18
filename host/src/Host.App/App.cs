using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Themes.Fluent;
using Avalonia.Threading;
using Serilog;
using TVTouch.Host.App.Runtime;
using TVTouch.Host.App.UI;

namespace TVTouch.Host.App;

/// <summary>Ứng dụng Avalonia (giao diện dựng bằng mã, không XAML).</summary>
public sealed class App : Application
{
    private HostRuntime? _runtime;
    private TrayController? _tray;
    private MainWindow? _main;

    /// <inheritdoc />
    public override void Initialize()
    {
        Styles.Add(new FluentTheme());
        RequestedThemeVariant = Avalonia.Styling.ThemeVariant.Default;
        Name = "TVTouch Host";
    }

    /// <inheritdoc />
    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            try
            {
                _runtime = new HostRuntime();
                _main = new MainWindow(_runtime);
                _runtime.ApprovalPrompt = (name, ct) => ApprovalDialog.AskAsync(_main, name, ct);
                _runtime.Start(_main.Screens);
                _tray = new TrayController(this, _runtime, ShowMain, () => Quit(desktop));
                if (!Program.StartMinimized) ShowMain();
                desktop.ShutdownRequested += (_, _) => Cleanup();
            }
            catch (Exception ex)
            {
                Log.Fatal(ex, "Startup failed");
                desktop.Shutdown(3);
            }
        }
        base.OnFrameworkInitializationCompleted();
    }

    private void ShowMain()
    {
        if (_main is null) return;
        _main.Show();
        if (_main.WindowState == WindowState.Minimized) _main.WindowState = WindowState.Normal;
        _main.Activate();
    }

    private void Quit(IClassicDesktopStyleApplicationLifetime desktop)
    {
        Cleanup();
        desktop.Shutdown();
    }

    private bool _cleaned;

    private void Cleanup()
    {
        if (_cleaned) return;
        _cleaned = true;
        try
        {
            _tray?.Dispose();
            if (_main is not null) _main.AllowClose = true;
            _runtime?.DisposeAsync().AsTask().Wait(TimeSpan.FromSeconds(3));
        }
        catch (Exception ex) { Log.Warning(ex, "Cleanup error"); }
    }
}
