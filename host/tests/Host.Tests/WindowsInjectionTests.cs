using System.Runtime.InteropServices;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Injection.Windows;
using Xunit;
using static TVTouch.Host.Injection.Windows.Win32;

namespace TVTouch.Host.Tests;

public class WindowsInjectionTests
{
    [Fact]
    public void Struct_sizes_match_documented_x64_layout()
    {
        if (IntPtr.Size != 8) return;
        Assert.Equal(96, Marshal.SizeOf<POINTER_INFO>());
        Assert.Equal(96 + 4 + 4 + 16 + 16 + 4 + 4, Marshal.SizeOf<POINTER_TOUCH_INFO>());
        Assert.Equal(144, Marshal.SizeOf<POINTER_TOUCH_INFO>());
        Assert.Equal(16, Marshal.OffsetOf<POINTER_INFO>(nameof(POINTER_INFO.sourceDevice)).ToInt32());
        Assert.Equal(32, Marshal.OffsetOf<POINTER_INFO>(nameof(POINTER_INFO.ptPixelLocation)).ToInt32());
        Assert.Equal(80, Marshal.OffsetOf<POINTER_INFO>(nameof(POINTER_INFO.PerformanceCount)).ToInt32());
        Assert.Equal(40, Marshal.SizeOf<INPUT>());
        Assert.Equal(8, Marshal.OffsetOf<INPUT>(nameof(INPUT.U)).ToInt32());
    }

    private static TouchContact C(int id, ContactPhase p, double x, double y, bool cancel = false) => new(id, p, x, y, 20, cancel);

    [Fact]
    public void Builder_down_update_up_flags_and_up_at_last_position()
    {
        var b = new TouchFrameBuilder { Bounds = (0, 0, 1920, 1080) };
        var f1 = b.Build([C(7, ContactPhase.Down, 100, 200)]);
        Assert.Single(f1);
        Assert.Equal(POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT, f1[0].pointerInfo.pointerFlags);
        Assert.Equal(PT_TOUCH, f1[0].pointerInfo.pointerType);
        Assert.Equal(0u, f1[0].pointerInfo.pointerId);
        Assert.Equal(TOUCH_MASK_CONTACTAREA | TOUCH_MASK_PRESSURE, f1[0].touchMask);
        Assert.Equal(512u, f1[0].pressure);
        Assert.Equal(90, f1[0].rcContact.left);
        Assert.Equal(110, f1[0].rcContact.right);

        var f2 = b.Build([C(7, ContactPhase.Update, 150, 210)]);
        Assert.Equal(POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT, f2[0].pointerInfo.pointerFlags);

        var f3 = b.Build([C(7, ContactPhase.Up, 999, 999)]);
        Assert.Equal(POINTER_FLAG_UP, f3[0].pointerInfo.pointerFlags);
        Assert.Equal(150, f3[0].pointerInfo.ptPixelLocation.x);
        Assert.Equal(210, f3[0].pointerInfo.ptPixelLocation.y);
        Assert.Equal(0, b.ActiveCount);
        Assert.Empty(b.Build([C(7, ContactPhase.Up, 1, 1)])); // Up lặp: không gửi gì
    }

    [Fact]
    public void Builder_includes_all_active_contacts_each_frame()
    {
        var b = new TouchFrameBuilder { Bounds = (0, 0, 1920, 1080) };
        b.Build([C(1, ContactPhase.Down, 10, 10), C(2, ContactPhase.Down, 500, 500)]);
        var f = b.Build([C(2, ContactPhase.Update, 520, 500)]);
        Assert.Equal(2, f.Length);
        Assert.Equal(10, f[0].pointerInfo.ptPixelLocation.x);
        Assert.Equal(POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT, f[0].pointerInfo.pointerFlags);
        Assert.Equal(1u, f[1].pointerInfo.pointerId);
    }

    [Fact]
    public void Builder_cancel_clamp_and_slot_limit()
    {
        var b = new TouchFrameBuilder { Bounds = (0, 0, 1920, 1080) };
        var f = b.Build([C(1, ContactPhase.Down, -50, 5000)]);
        Assert.Equal(0, f[0].pointerInfo.ptPixelLocation.x);
        Assert.Equal(1079, f[0].pointerInfo.ptPixelLocation.y);
        var c = b.Build([C(1, ContactPhase.Up, 0, 0, cancel: true)]);
        Assert.Equal(POINTER_FLAG_UP | POINTER_FLAG_CANCELED, c[0].pointerInfo.pointerFlags);

        var many = Enumerable.Range(0, 12).Select(i => C(i, ContactPhase.Down, i * 10, 10)).ToList();
        Assert.Equal(TouchFrameBuilder.MaxContacts, b.Build(many).Length);
        b.Reset();
        Assert.Equal(0, b.ActiveCount);
    }

    [Fact]
    public void Absolute_normalization_and_wheel_units()
    {
        var vd = (Left: -1920, Top: 0, Width: 3840, Height: 1080);
        Assert.Equal((0, 0), VirtualDesktop.Normalize(-1920, 0, vd));
        Assert.Equal((65535, 65535), VirtualDesktop.Normalize(1919, 1079, vd));
        Assert.InRange(VirtualDesktop.Normalize(0, 0, vd).Dx, 32760, 32776);

        double w = 0, h = 0;
        var (wheel, hwheel) = WindowsMouseOutput.WheelUnits(10, 30, ref w, ref h);
        Assert.Equal(60, wheel);   // ngón đi xuống 30 px ⇒ WHEEL dương (cuộn lên)
        Assert.Equal(-20, hwheel); // ngón sang phải ⇒ HWHEEL âm
    }

    [Fact]
    public void Keyboard_chord_sequence()
    {
        var inputs = WindowsKeyboard.BuildChord(KeyChord.Parse("Win+Tab"));
        Assert.Equal(4, inputs.Length);
        Assert.Equal(0x5B, inputs[0].U.ki.wVk);
        Assert.Equal(0x09, inputs[1].U.ki.wVk);
        Assert.Equal(KEYEVENTF_KEYUP, inputs[2].U.ki.dwFlags & KEYEVENTF_KEYUP);
        Assert.Equal(0x5B, inputs[3].U.ki.wVk);
        Assert.Equal((ushort)0x44, WindowsKeyboard.VirtualKey(Key.D)!.Value.Vk);
    }
}
