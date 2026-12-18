using TVTouch.Host.Core.Injection;
using TVTouch.Host.Injection.MacOS;
using Xunit;

namespace TVTouch.Host.Tests;

public class MacInjectionTests
{
    [Fact]
    public void Keycodes_flags_and_scroll()
    {
        Assert.Equal((ushort)0x18, MacKeyboard.KeyCode(Key.Equal));
        Assert.Equal((ushort)0x1B, MacKeyboard.KeyCode(Key.Minus));
        Assert.Equal((ushort)0x7E, MacKeyboard.KeyCode(Key.Up));
        Assert.Equal((ushort)0x67, MacKeyboard.KeyCode(Key.F11));
        Assert.Equal((ushort)0x02, MacKeyboard.KeyCode(Key.D));
        Assert.Equal((ushort)0x1D, MacKeyboard.KeyCode(Key.D0));
        Assert.Equal(0x100000UL | 0x40000UL, MacKeyboard.Flags(KeyModifiers.Meta | KeyModifiers.Ctrl));
        Assert.Equal((10, -5), MacMouseOutput.ScrollDeltas(-10, 20, 2));
        Assert.Equal(1, MacMouseOutput.PhaseValue(ScrollPhase.Began));
        Assert.Equal(4, MacMouseOutput.PhaseValue(ScrollPhase.Ended));
        Assert.Equal((960.0, 540.0), MacCoordinates.ToPoints(1920, 1080, 2));
    }

    [Fact]
    public void Initialize_is_safe_off_macos()
    {
        if (OperatingSystem.IsMacOS()) return;
        using var m = new MacMouseOutput();
        Assert.False(m.Initialize(new InjectorContext(TVTouch.Host.Core.Mapping.StaticDisplayProvider.Default1080p, 0.27, new())));
        m.MoveTo(1, 1, false);
        Assert.False(MacAccessibility.IsTrusted(false));
    }
}
