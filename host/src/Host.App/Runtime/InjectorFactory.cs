using Serilog;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Util;
using TVTouch.Host.Injection.Linux;
using TVTouch.Host.Injection.MacOS;
using TVTouch.Host.Injection.Windows;

namespace TVTouch.Host.App.Runtime;

/// <summary>Bộ tạo sự kiện đã khởi tạo cho nền tảng hiện tại.</summary>
public sealed record InjectorSet(ITouchInjector Touch, IKeyboardInjector? Keyboard, IMouseOutput? Mouse, string? Error);

/// <summary>Chọn bộ tạo sự kiện theo HĐH và chế độ nhập (spec 6.1, 6.4).</summary>
public static class InjectorFactory
{
    /// <summary>Tạo và khởi tạo. Lỗi ⇒ <see cref="NullInjector"/> + thông báo.</summary>
    public static InjectorSet Create(InputMode mode, InjectorContext ctx, IClock clock)
    {
        IKeyboardInjector? keyboard = null;
        IMouseOutput? mouse = null;
        try
        {
            if (OperatingSystem.IsWindows())
            {
                keyboard = new WindowsKeyboard();
                mouse = new WindowsMouseOutput();
                mouse.Initialize(ctx);
            }
            else if (OperatingSystem.IsMacOS())
            {
                keyboard = new MacKeyboard();
                mouse = new MacMouseOutput();
                if (!mouse.Initialize(ctx)) mouse = null;
            }
            else if (OperatingSystem.IsLinux())
            {
                keyboard = new LinuxKeyboard();
                var p = new LinuxPointer();
                mouse = p.Initialize(ctx) ? p : null;
            }
            if (keyboard is not null && !keyboard.Initialize()) { keyboard.Dispose(); keyboard = null; }

            // macOS không có tiêm chạm công khai ⇒ luôn chế độ chuột.
            bool touch = mode == InputMode.Touch && !OperatingSystem.IsMacOS();
            ITouchInjector injector;
            if (touch && OperatingSystem.IsWindows()) injector = new WindowsTouchInjector();
            else if (touch && OperatingSystem.IsLinux()) injector = new LinuxTouchInjector();
            else if (mouse is not null)
                injector = new MouseEmulator(mouse, keyboard, clock, new MouseEmulatorOptions
                {
                    ZoomModifier = PlatformInfo.ZoomModifier(PlatformInfo.Current),
                });
            else injector = new NullInjector();

            if (!injector.Initialize(ctx))
            {
                string err = OperatingSystem.IsLinux() ? "uinput" : injector.Name;
                Log.Error("Injector {Name} failed to initialise; falling back to null injector", injector.Name);
                injector.Dispose();
                return new InjectorSet(new NullInjector(), keyboard, mouse, err);
            }
            Log.Information("Injector: {Name} (mode {Mode})", injector.Name, mode);
            return new InjectorSet(injector, keyboard, mouse, null);
        }
        catch (Exception ex)
        {
            Log.Error(ex, "Injector creation failed");
            return new InjectorSet(new NullInjector(), keyboard, mouse, ex.Message);
        }
    }
}
