using TVTouch.Host.Core.Injection;
using TVTouch.Host.Injection.Linux;
using Xunit;
using static TVTouch.Host.Injection.Linux.EvCodes;

namespace TVTouch.Host.Tests;

public class LinuxInjectionTests
{
    private static TouchContact C(int id, ContactPhase p, double x, double y) => new(id, p, x, y, 12);
    private static InputEvent E(ushort t, ushort c, int v) => new(t, c, v);

    [Fact]
    public void Single_touch_down_move_up_sequence()
    {
        var enc = new UinputTouchEncoder { Origin = (0, 0), Size = (1920, 1080) };
        var down = enc.Encode([C(5, ContactPhase.Down, 100.4, 200.6)]);
        Assert.Equal(new[]
        {
            E(EV_ABS, ABS_MT_SLOT, 0), E(EV_ABS, ABS_MT_TRACKING_ID, 1), E(EV_ABS, ABS_MT_TOUCH_MAJOR, 12), E(EV_ABS, ABS_MT_PRESSURE, 128),
            E(EV_ABS, ABS_MT_POSITION_X, 100), E(EV_ABS, ABS_MT_POSITION_Y, 201),
            E(EV_KEY, BTN_TOUCH, 1), E(EV_KEY, BTN_TOOL_FINGER, 1),
            E(EV_ABS, ABS_X, 100), E(EV_ABS, ABS_Y, 201), E(EV_SYN, SYN_REPORT, 0),
        }, down);

        var move = enc.Encode([C(5, ContactPhase.Update, 150, 201)]);
        Assert.Equal(new[] { E(EV_ABS, ABS_MT_POSITION_X, 150), E(EV_ABS, ABS_X, 150), E(EV_ABS, ABS_Y, 201), E(EV_SYN, SYN_REPORT, 0) }, move);

        Assert.Empty(enc.Encode([C(5, ContactPhase.Update, 150, 201)])); // không đổi ⇒ không gửi

        var up = enc.Encode([C(5, ContactPhase.Up, 150, 201)]);
        Assert.Equal(new[] { E(EV_ABS, ABS_MT_TRACKING_ID, -1), E(EV_KEY, BTN_TOUCH, 0), E(EV_KEY, BTN_TOOL_FINGER, 0), E(EV_SYN, SYN_REPORT, 0) }, up);
    }

    [Fact]
    public void Two_fingers_use_separate_slots_and_new_tracking_ids()
    {
        var enc = new UinputTouchEncoder { Origin = (-1920, 0), Size = (3840, 1080) };
        var ev = enc.Encode([C(1, ContactPhase.Down, -1920, 0), C(2, ContactPhase.Down, 0, 0)]);
        Assert.Contains(E(EV_ABS, ABS_MT_SLOT, 1), ev);
        Assert.Contains(E(EV_ABS, ABS_MT_TRACKING_ID, 2), ev);
        Assert.Contains(E(EV_ABS, ABS_MT_POSITION_X, 1920), ev); // display-relative to desktop origin
        Assert.Single(ev, e => e == E(EV_KEY, BTN_TOUCH, 1));
        var lift1 = enc.Encode([C(1, ContactPhase.Up, 0, 0)]);
        Assert.Equal(E(EV_ABS, ABS_MT_SLOT, 0), lift1[0]);
        Assert.DoesNotContain(E(EV_KEY, BTN_TOUCH, 0), lift1);
        Assert.Contains(E(EV_ABS, ABS_X, 1920), lift1); // ABS_X theo điểm còn lại
        var again = enc.Encode([C(9, ContactPhase.Down, 10, 10)]);
        Assert.Contains(E(EV_ABS, ABS_MT_TRACKING_ID, 3), again);
    }

    [Fact]
    public void Clamps_to_range_and_serializes_24_byte_events()
    {
        var enc = new UinputTouchEncoder { Size = (100, 50) };
        var ev = enc.Encode([C(1, ContactPhase.Down, 500, -3)]);
        Assert.Contains(E(EV_ABS, ABS_MT_POSITION_X, 99), ev);
        Assert.Contains(E(EV_ABS, ABS_MT_POSITION_Y, 0), ev);
        if (IntPtr.Size == 8)
        {
            var buf = InputEvent.Serialize([E(EV_ABS, ABS_MT_TRACKING_ID, -1)]);
            Assert.Equal(24, buf.Length);
            Assert.Equal(new byte[] { 3, 0, 0x39, 0, 0xff, 0xff, 0xff, 0xff }, buf[16..]);
        }
    }

    [Fact]
    public void Device_spec_and_struct_sizes()
    {
        var spec = LinuxTouchInjector.BuildSpec(1920, 1080, 0.5);
        Assert.Contains(INPUT_PROP_DIRECT, spec.Props);
        Assert.Contains(spec.Axes, a => a.Code == ABS_MT_POSITION_X && a.Max == 1919 && a.Resolution == 2);
        Assert.Equal(28, System.Runtime.InteropServices.Marshal.SizeOf<UinputAbsSetup>());
        Assert.Equal(92, System.Runtime.InteropServices.Marshal.SizeOf<UinputSetup>());
    }

    [Fact]
    public void Keyboard_chord_and_scroll_encoding()
    {
        var ev = LinuxKeyboard.EncodeChord(KeyChord.Parse("Meta+D"));
        Assert.Equal(E(EV_KEY, KEY_LEFTMETA, 1), ev[0]);
        Assert.Contains(E(EV_KEY, KEY_D, 1), ev);
        Assert.Equal(E(EV_KEY, KEY_LEFTMETA, 0), ev[^2]);
        Assert.Equal((ushort)KEY_F11, LinuxKeyboard.KeyCode(Key.F11));
        Assert.Equal((ushort)KEY_0, LinuxKeyboard.KeyCode(Key.D0));

        double a = 0, b = 0, c = 0, d = 0;
        var s1 = LinuxPointer.EncodeScroll(0, 30, ref a, ref b, ref c, ref d);
        Assert.Equal(new[] { E(EV_REL, REL_WHEEL_HI_RES, 60), E(EV_SYN, SYN_REPORT, 0) }, s1);
        var s2 = LinuxPointer.EncodeScroll(0, 30, ref a, ref b, ref c, ref d);
        Assert.Equal(new[] { E(EV_REL, REL_WHEEL_HI_RES, 60), E(EV_REL, REL_WHEEL, 1), E(EV_SYN, SYN_REPORT, 0) }, s2);
    }
}
