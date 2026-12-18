using TVTouch.Host.Core.Gestures;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Touch;
using TVTouch.Host.Core.Util;
using Xunit;

namespace TVTouch.Host.Tests;

public class GestureRecognizerTests
{
    private const double MmPerPx = 0.5;
    private static TouchFrame F(byte id, TouchPhase p, double x, double y) => new(id, p, 0, 0, x, y, 10, 8, 200, 255, 0);

    private static List<TouchFrame> Delivered(IEnumerable<GestureResult> results) => results.SelectMany(r => r.Batches).SelectMany(b => b).ToList();

    [Fact]
    public void Three_finger_swipe_up_is_recognized_and_swallowed()
    {
        var g = new GestureRecognizer(GestureMap.Defaults()) { MmPerPx = MmPerPx };
        var results = new List<GestureResult>();
        long t = 0;
        results.Add(g.Process([F(0, TouchPhase.Down, 500, 800)], t));
        t += 20_000; results.Add(g.Process([F(0, TouchPhase.Update, 500, 800), F(1, TouchPhase.Down, 600, 800)], t));
        t += 20_000; results.Add(g.Process([F(0, TouchPhase.Update, 500, 800), F(1, TouchPhase.Update, 600, 800), F(2, TouchPhase.Down, 700, 800)], t));
        // vuốt lên 160 px = 80 mm trong ~160 ms
        for (int i = 1; i <= 8; i++)
        {
            t += 20_000;
            double y = 800 - i * 20;
            results.Add(g.Process([F(0, TouchPhase.Update, 500, y), F(1, TouchPhase.Update, 600, y), F(2, TouchPhase.Update, 700, y)], t));
        }
        t += 20_000; results.Add(g.Process([F(0, TouchPhase.Up, 500, 640), F(1, TouchPhase.Up, 600, 640), F(2, TouchPhase.Up, 700, 640)], t));

        var gesture = Assert.Single(results.SelectMany(r => r.Gestures));
        Assert.Equal(GestureKind.ThreeFingerSwipeUp, gesture.Kind);
        Assert.Equal(3, gesture.Fingers);

        var delivered = Delivered(results);
        // Ngón 0 đã đi thẳng rồi bị huỷ; ngón 1, 2 không bao giờ tới HĐH; không có Up thường.
        Assert.DoesNotContain(delivered, f => f.Id is 1 or 2);
        var id0 = delivered.Where(f => f.Id == 0).ToList();
        Assert.Equal(TouchPhase.Down, id0.First().Phase);
        var last = id0.Last();
        Assert.Equal(TouchPhase.Up, last.Phase);
        Assert.True(last.Canceled);
        Assert.Single(id0, f => f.Phase == TouchPhase.Up);
    }

    [Fact]
    public void Two_finger_tap_in_mouse_mode_becomes_right_click_without_left_click()
    {
        var map = GestureMap.Defaults();
        var g = new GestureRecognizer(map) { MmPerPx = MmPerPx, InputMode = InputMode.Mouse };
        var clock = new ManualClock(0);
        var mouse = new FakeMouseOutput();
        var emu = new MouseEmulator(mouse, null, clock, new MouseEmulatorOptions { MmPerPx = MmPerPx });
        var gestures = new List<RecognizedGesture>();

        void Run(GestureResult r)
        {
            foreach (var b in r.Batches)
                emu.Inject(b.Where(f => f.Phase != TouchPhase.Hover).Select(f => new TouchContact(f.Id, f.Phase == TouchPhase.Down ? ContactPhase.Down : f.Phase == TouchPhase.Up ? ContactPhase.Up : ContactPhase.Update, f.Px, f.Py, 10, f.Canceled)).ToList());
            gestures.AddRange(r.Gestures);
        }

        Run(g.Process([F(0, TouchPhase.Down, 500, 500)], clock.NowUs));
        clock.AdvanceMs(30); Run(g.Process([F(0, TouchPhase.Update, 500, 500), F(1, TouchPhase.Down, 560, 500)], clock.NowUs));
        clock.AdvanceMs(60); Run(g.Process([F(0, TouchPhase.Update, 501, 500), F(1, TouchPhase.Update, 561, 500)], clock.NowUs));
        clock.AdvanceMs(60); Run(g.Process([F(0, TouchPhase.Up, 501, 500), F(1, TouchPhase.Up, 561, 500)], clock.NowUs));

        var gesture = Assert.Single(gestures);
        Assert.Equal(GestureKind.TwoFingerTap, gesture.Kind);
        Assert.Equal(BuiltInAction.RightClick, map.Find(gesture.Kind)!.BuiltIn);
        Assert.DoesNotContain(mouse.Calls, c => c.Kind is "down" or "up");
    }

    [Fact]
    public void Two_finger_pinch_in_touch_mode_is_delayed_at_most_80ms_then_delivered()
    {
        var g = new GestureRecognizer(GestureMap.Defaults()) { MmPerPx = MmPerPx };
        var r1 = g.Process([F(0, TouchPhase.Down, 500, 500)], 0);
        Assert.Equal(TouchPhase.Down, Delivered([r1]).Single().Phase);
        var r2 = g.Process([F(0, TouchPhase.Update, 500, 500), F(1, TouchPhase.Down, 700, 500)], 10_000);
        Assert.DoesNotContain(Delivered([r2]), f => f.Id == 1);
        Assert.Equal(90_000, g.NextDeadlineUs());
        var r3 = g.Tick(89_000);
        Assert.Empty(Delivered([r3]));
        var r4 = g.Tick(90_000);
        var d = Delivered([r4]);
        Assert.Equal((1, TouchPhase.Down), (d.Single().Id, d.Single().Phase));
        var r5 = g.Process([F(0, TouchPhase.Update, 480, 500), F(1, TouchPhase.Update, 720, 500)], 100_000);
        Assert.Equal(2, Delivered([r5]).Count);
    }

    [Fact]
    public void Single_finger_passes_through_without_delay()
    {
        var g = new GestureRecognizer(GestureMap.Defaults()) { MmPerPx = MmPerPx };
        Assert.Single(Delivered([g.Process([F(0, TouchPhase.Down, 1, 1)], 0)]));
        Assert.Single(Delivered([g.Process([F(0, TouchPhase.Update, 2, 1)], 16_000)]));
        Assert.Single(Delivered([g.Process([F(0, TouchPhase.Up, 2, 1)], 32_000)]));
        Assert.Null(g.NextDeadlineUs());
    }

    [Fact]
    public void Four_finger_swipe_up_and_slow_three_finger_movement()
    {
        var g = new GestureRecognizer(GestureMap.Defaults()) { MmPerPx = 1.0 };
        var gs = new List<RecognizedGesture>();
        gs.AddRange(g.Process([F(0, TouchPhase.Down, 100, 500), F(1, TouchPhase.Down, 200, 500), F(2, TouchPhase.Down, 300, 500), F(3, TouchPhase.Down, 400, 500)], 0).Gestures);
        gs.AddRange(g.Process([F(0, TouchPhase.Update, 100, 400), F(1, TouchPhase.Update, 200, 400), F(2, TouchPhase.Update, 300, 400), F(3, TouchPhase.Update, 400, 400)], 100_000).Gestures);
        Assert.Equal(GestureKind.FourFingerSwipeUp, Assert.Single(gs).Kind);

        var g2 = new GestureRecognizer(GestureMap.Defaults()) { MmPerPx = 1.0 };
        g2.Process([F(0, TouchPhase.Down, 100, 500), F(1, TouchPhase.Down, 200, 500), F(2, TouchPhase.Down, 300, 500)], 0);
        // quá 600 ms mới đủ quãng ⇒ không nhận
        var late = g2.Process([F(0, TouchPhase.Update, 100, 400), F(1, TouchPhase.Update, 200, 400), F(2, TouchPhase.Update, 300, 400)], 700_000);
        Assert.Empty(late.Gestures);
        Assert.Empty(Delivered([late]));
    }
}

public class GestureActionTests
{
    private sealed class Launcher : IProcessLauncher
    {
        public List<string> Calls { get; } = new();
        public void Launch(string path, string? args) => Calls.Add("launch " + path);
        public void OpenUrl(string url) => Calls.Add("url " + url);
        public void RunShell(string command) => Calls.Add("sh " + command);
    }

    [Fact]
    public void Executor_maps_builtins_to_platform_hotkeys_and_blocks_unsafe_urls()
    {
        var kb = new FakeInjector();
        var l = new Launcher();
        var exec = new GestureActionExecutor(kb, l, HostPlatform.Windows);
        var g = new RecognizedGesture(GestureKind.ThreeFingerSwipeUp, 0, 0, 3);
        exec.Execute(GestureAction.Of(BuiltInAction.TaskView), g);
        exec.Execute(GestureAction.Of(BuiltInAction.ShowDesktop), g);
        exec.Execute(new GestureAction { Type = GestureActionType.OpenUrl, Url = "file:///etc/passwd" }, g);
        exec.Execute(new GestureAction { Type = GestureActionType.OpenUrl, Url = "https://example.com" }, g);
        exec.Execute(new GestureAction { Type = GestureActionType.Hotkey, Keys = "Ctrl+Alt+T" }, g);
        Assert.Equal(["Meta+Tab", "Meta+D", "Ctrl+Alt+T"], kb.Calls.Select(c => c.Detail!).ToArray());
        Assert.Equal(["url https://example.com"], l.Calls);

        var mac = new FakeInjector();
        new GestureActionExecutor(mac, l, HostPlatform.MacOS).Execute(GestureAction.Of(BuiltInAction.TaskView), g);
        Assert.Equal("Ctrl+Up", mac.Calls.Single().Detail);
    }

    [Fact]
    public void Key_chords_parse()
    {
        Assert.Equal(new KeyChord(KeyModifiers.Meta, Key.Tab), KeyChord.Parse("Win+Tab"));
        Assert.Equal(new KeyChord(KeyModifiers.Meta, Key.Equal), KeyChord.Parse("cmd+plus"));
        Assert.Equal(new KeyChord(KeyModifiers.Ctrl | KeyModifiers.Alt, Key.T), KeyChord.Parse("Ctrl+Alt+T"));
        Assert.Equal(new KeyChord(KeyModifiers.None, Key.F11), KeyChord.Parse("F11"));
        Assert.Equal(new KeyChord(KeyModifiers.Ctrl, Key.D5), KeyChord.Parse("Ctrl+5"));
        Assert.False(KeyChord.TryParse("Ctrl+Bogus", out _));
        Assert.False(KeyChord.TryParse("A+B", out _));
    }

    [Fact]
    public void Gesture_map_roundtrips_through_json()
    {
        var path = Path.Combine(Path.GetTempPath(), "tvt-gest-" + Guid.NewGuid() + ".json");
        try
        {
            var m = GestureMap.Defaults();
            m.Bindings.Add(new GestureBinding { Gesture = GestureKind.ThreeFingerSwipeLeft, Action = new GestureAction { Type = GestureActionType.LaunchApp, Path = "/usr/bin/gedit", Args = "--new-window" } });
            m.Save(path);
            var back = GestureMap.Load(path);
            Assert.Equal(5, back.Bindings.Count);
            Assert.Equal("/usr/bin/gedit", back.Find(GestureKind.ThreeFingerSwipeLeft)!.Path);
            Assert.Equal(BuiltInAction.TaskView, back.Find(GestureKind.ThreeFingerSwipeUp)!.BuiltIn);
            Assert.Contains("\"threeFingerSwipeLeft\"", File.ReadAllText(path));
        }
        finally { File.Delete(path); }
    }
}

public class MouseEmulatorTests
{
    private static (MouseEmulator Emu, FakeMouseOutput Mouse, FakeInjector Kb, ManualClock Clock) Make()
    {
        var clock = new ManualClock(0);
        var mouse = new FakeMouseOutput();
        var kb = new FakeInjector();
        return (new MouseEmulator(mouse, kb, clock, new MouseEmulatorOptions { MmPerPx = 1.0, ZoomModifier = KeyModifiers.Meta }), mouse, kb, clock);
    }

    private static TouchContact C(int id, ContactPhase p, double x, double y, bool cancel = false) => new(id, p, x, y, 10, cancel);

    [Fact]
    public void Tap_is_left_click_at_down_position()
    {
        var (emu, mouse, _, clock) = Make();
        emu.Inject([C(0, ContactPhase.Down, 100, 100)]);
        clock.AdvanceMs(50);
        emu.Inject([C(0, ContactPhase.Update, 101, 100)]);
        emu.Inject([C(0, ContactPhase.Up, 101, 100)]);
        Assert.Equal(["move", "down:Left", "up:Left"], mouse.Summary.ToArray());
        Assert.Equal(100, mouse.Calls[1].X);
    }

    [Fact]
    public void Drag_presses_after_slop_and_releases_on_up()
    {
        var (emu, mouse, _, clock) = Make();
        emu.Inject([C(0, ContactPhase.Down, 100, 100)]);
        clock.AdvanceMs(16); emu.Inject([C(0, ContactPhase.Update, 103, 100)]);
        clock.AdvanceMs(16); emu.Inject([C(0, ContactPhase.Update, 120, 100)]);
        clock.AdvanceMs(16); emu.Inject([C(0, ContactPhase.Update, 140, 100)]);
        emu.Inject([C(0, ContactPhase.Up, 140, 100)]);
        Assert.Equal(["move", "down:Left", "move:drag", "move:drag", "up:Left"], mouse.Summary.ToArray());
    }

    [Fact]
    public void Hold_still_600ms_is_right_click()
    {
        var (emu, mouse, _, clock) = Make();
        emu.Inject([C(0, ContactPhase.Down, 100, 100)]);
        for (int i = 0; i < 40; i++) { clock.AdvanceMs(16); emu.Inject([C(0, ContactPhase.Update, 101, 101)]); }
        emu.Inject([C(0, ContactPhase.Up, 101, 101)]);
        Assert.Equal(["move", "down:Right", "up:Right"], mouse.Summary.Take(3).ToArray());
        Assert.DoesNotContain("down:Left", mouse.Summary);
    }

    [Fact]
    public void Two_fingers_scroll_with_phases_and_pinch_zooms()
    {
        var (emu, mouse, kb, clock) = Make();
        emu.Inject([C(0, ContactPhase.Down, 100, 100)]);
        emu.Inject([C(0, ContactPhase.Update, 100, 100), C(1, ContactPhase.Down, 200, 100)]);
        for (int i = 1; i <= 5; i++)
        {
            clock.AdvanceMs(16);
            emu.Inject([C(0, ContactPhase.Update, 100, 100 + i * 10), C(1, ContactPhase.Update, 200, 100 + i * 10)]);
        }
        // giãn 100 → 130 px (+30%) ⇒ zoom in
        emu.Inject([C(0, ContactPhase.Update, 85, 150), C(1, ContactPhase.Update, 215, 150)]);
        emu.Inject([C(0, ContactPhase.Up, 85, 150), C(1, ContactPhase.Up, 215, 150)]);
        var scroll = mouse.Calls.Where(c => c.Kind == "scroll").ToList();
        Assert.Equal("Began", scroll.First().Detail);
        Assert.Equal("Ended", scroll.Last().Detail);
        Assert.All(scroll.Skip(1).SkipLast(1), s => Assert.Equal("Changed", s.Detail));
        Assert.True(scroll.Where(s => s.Detail != "Ended").Sum(s => s.Y) > 0);
        Assert.DoesNotContain(mouse.Calls, c => c.Kind == "down");
        Assert.Equal("Meta+Equal", Assert.Single(kb.Calls).Detail);
    }

    [Fact]
    public void Canceled_primary_does_not_click()
    {
        var (emu, mouse, _, _) = Make();
        emu.Inject([C(0, ContactPhase.Down, 100, 100)]);
        emu.Inject([C(0, ContactPhase.Up, 100, 100, cancel: true)]);
        Assert.Equal(["move"], mouse.Summary.ToArray());
    }
}
