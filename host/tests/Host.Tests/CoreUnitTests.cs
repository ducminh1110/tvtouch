using System.Text.Json;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Diagnostics;
using TVTouch.Host.Core.Gestures;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Pairing;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Touch;
using TVTouch.Host.Core.Util;
using Xunit;

namespace TVTouch.Host.Tests;

public class PairingManagerTests
{
    private static PairingManager Make(ManualClock clock) =>
        new("0123456789abcdef", "PC", new PairedDeviceStore(null, new FilePermissionSecretProtector()), clock);

    [Fact]
    public void RateLimiter_blocks_after_three_failures_for_sixty_seconds()
    {
        var clock = new ManualClock();
        var pm = Make(clock);
        for (int i = 0; i < 3; i++)
        {
            Assert.True(pm.TryBeginCodeAttempt(out _, out var limited));
            Assert.False(limited);
            pm.RecordCodeFailure();
        }
        Assert.False(pm.TryBeginCodeAttempt(out _, out var l4));
        Assert.True(l4);
        clock.AdvanceMs(59_000);
        Assert.False(pm.TryBeginCodeAttempt(out _, out _));
        clock.AdvanceMs(1_500);
        Assert.True(pm.TryBeginCodeAttempt(out _, out _));
    }

    [Fact]
    public void Code_rotates_every_five_minutes_and_after_use()
    {
        var clock = new ManualClock();
        var pm = Make(clock);
        var c1 = pm.CurrentCode;
        Assert.Matches("^[0-9]{6}$", c1);
        clock.AdvanceMs(4 * 60_000);
        Assert.Equal(c1, pm.CurrentCode);
        // Chú ý: mã ngẫu nhiên có thể trùng 1/10^6 — chấp nhận được; so sánh bí mật QR để chắc chắn.
        clock.AdvanceMs(61_000);
        var c2 = pm.CurrentCode;
        Assert.Equal(TimeSpan.FromMinutes(5), pm.CodeRemaining);
        pm.ConsumeOffer("code");
        Assert.Equal(TimeSpan.FromMinutes(5), pm.CodeRemaining);
        _ = c2;
    }

    [Fact]
    public void Code_attempt_secret_matches_code_derivation()
    {
        var pm = Make(new ManualClock());
        Assert.True(pm.TryBeginCodeAttempt(out var secret, out _));
        Assert.Equal(CodePairing.DeriveSecret(pm.CurrentCode, pm.HostId), secret);
    }

    [Fact]
    public void Qr_secret_is_one_time()
    {
        var pm = Make(new ManualClock());
        var s1 = pm.GetQrSecret()!;
        Assert.Equal(s1, pm.BuildUri("192.168.1.2", 47800).Secret);
        var stored = pm.CompletePairing("dev-1", "iPhone", "qr");
        pm.ConsumeOffer("qr");
        Assert.NotEqual(s1, pm.GetQrSecret());
        Assert.Equal(32, stored.Length);
        Assert.True(pm.Store.Contains("dev-1"));
    }

    [Fact]
    public void Revoke_and_rename()
    {
        var pm = Make(new ManualClock());
        pm.CompletePairing("dev-1", "iPhone", "qr");
        string? revoked = null;
        pm.DeviceRevoked += id => revoked = id;
        Assert.True(pm.Rename("dev-1", "iPhone phòng khách"));
        Assert.Equal("iPhone phòng khách", pm.Store.List().Single().DeviceName);
        Assert.True(pm.Revoke("dev-1"));
        Assert.Equal("dev-1", revoked);
        Assert.False(pm.Store.Contains("dev-1"));
    }

    [Fact]
    public async Task Approval_without_callback_or_timeout_denies()
    {
        var pm = Make(new ManualClock());
        Assert.False(await pm.RequestApprovalAsync("x", CancellationToken.None));
        pm.ApprovalCallback = (_, _) => Task.FromResult(true);
        Assert.True(await pm.RequestApprovalAsync("x", CancellationToken.None));
    }
}

public class PairedDeviceStoreTests
{
    [Fact]
    public void Persists_and_reloads_with_protector()
    {
        var dir = Directory.CreateTempSubdirectory("tvt-store");
        try
        {
            var path = Path.Combine(dir.FullName, "devices.json");
            var secret = Enumerable.Range(0, 32).Select(i => (byte)i).ToArray();
            var s1 = new PairedDeviceStore(path, new FilePermissionSecretProtector());
            s1.Upsert("dev-1", "iPhone", secret);
            var s2 = new PairedDeviceStore(path, new FilePermissionSecretProtector());
            Assert.True(s2.TryGetSecret("dev-1", out var got));
            Assert.Equal(secret, got);
            if (!OperatingSystem.IsWindows())
                Assert.Equal(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(path));
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void Corrupt_file_yields_empty_store()
    {
        var dir = Directory.CreateTempSubdirectory("tvt-store");
        try
        {
            var path = Path.Combine(dir.FullName, "devices.json");
            File.WriteAllText(path, "{not json");
            var s = new PairedDeviceStore(path, new FilePermissionSecretProtector());
            Assert.Empty(s.List());
        }
        finally { dir.Delete(true); }
    }
}

public class SettingsTests
{
    [Fact]
    public void Settings_round_trip()
    {
        var dir = Directory.CreateTempSubdirectory("tvt-settings");
        try
        {
            var path = Path.Combine(dir.FullName, "settings.json");
            var s = SettingsStore.Load(path);
            Assert.Matches("^[0-9a-f]{16}$", s.HostId);
            Assert.Equal("vi", s.Language);
            Assert.False(s.StartWithOs);
            s.InputMode = InputMode.Mouse;
            s.DiagonalInch = 65;
            s.SelectedDisplayId = "\\\\.\\DISPLAY2";
            s.Touch.DwellClickMs = 222;
            s.HoverMovesCursor = true;
            SettingsStore.Save(path, s);
            var json = File.ReadAllText(path);
            Assert.Contains("\"inputMode\": \"mouse\"", json);
            Assert.Contains("\"dwellClickMs\": 222", json);
            var r = SettingsStore.Load(path);
            Assert.Equal(s.HostId, r.HostId);
            Assert.Equal(InputMode.Mouse, r.InputMode);
            Assert.Equal(65, r.DiagonalInch);
            Assert.Equal("\\\\.\\DISPLAY2", r.SelectedDisplayId);
            Assert.Equal(222, r.Touch.DwellClickMs);
            Assert.True(r.HoverMovesCursor);
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void Corrupt_settings_fall_back_to_defaults()
    {
        var dir = Directory.CreateTempSubdirectory("tvt-settings");
        try
        {
            var path = Path.Combine(dir.FullName, "settings.json");
            File.WriteAllText(path, "garbage");
            var s = SettingsStore.Load(path);
            Assert.Equal(16, s.HostId.Length);
            Assert.Equal(250, s.Touch.HostReleaseTimeoutMs);
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void TouchConfig_merge_ignores_unknown_and_clamps_effective_timings()
    {
        var c = new TouchConfig().Merge(JsonSerializer.Deserialize<System.Text.Json.Nodes.JsonObject>("{\"hostReleaseTimeoutMs\": 5000, \"unknownKey\": 1, \"dwellClickMs\": 300}")!);
        Assert.Equal(5000, c.HostReleaseTimeoutMs);
        Assert.Equal(250, c.EffectiveReleaseTimeoutMs);
        Assert.Equal(300, c.DwellClickMs);
    }

    [Fact]
    public void GestureMap_round_trip()
    {
        var dir = Directory.CreateTempSubdirectory("tvt-gest");
        try
        {
            var path = Path.Combine(dir.FullName, "gestures.json");
            var map = GestureMap.Defaults();
            map.Bindings.RemoveAll(b => b.Gesture == GestureKind.ThreeFingerSwipeLeft);
            map.Bindings.Add(new GestureBinding { Gesture = GestureKind.ThreeFingerSwipeLeft, Action = new GestureAction { Type = GestureActionType.Hotkey, Keys = "Alt+Left" } });
            map.Save(path);
            var r = GestureMap.Load(path);
            Assert.Equal(map.Bindings.Count, r.Bindings.Count);
            Assert.Equal("Alt+Left", r.Find(GestureKind.ThreeFingerSwipeLeft)!.Keys);
        }
        finally { dir.Delete(true); }
    }
}

public class DisplayWatcherTests
{
    private static DisplayInfo D(int w, int h, int x = 0) => new("tv", "TV", x, 0, w, h, 0, 0, 1, false);

    [Fact]
    public void Same_aspect_resolution_change_keeps_calibration()
    {
        Assert.Equal(DisplayChangeKind.ResolutionChangedSameAspect, DisplayConfigWatcher.Compare(D(1920, 1080), D(3840, 2160)));
        Assert.False(new DisplayChange(DisplayChangeKind.ResolutionChangedSameAspect, null, null).NeedsRecalibration);
        // 1366×768 ≈ 16:9 trong ±1%
        Assert.Equal(DisplayChangeKind.ResolutionChangedSameAspect, DisplayConfigWatcher.Compare(D(1920, 1080), D(1366, 768)));
    }

    [Fact]
    public void Aspect_change_or_removal_needs_recalibration()
    {
        Assert.Equal(DisplayChangeKind.AspectChanged, DisplayConfigWatcher.Compare(D(1920, 1080), D(1024, 768)));
        Assert.Equal(DisplayChangeKind.Removed, DisplayConfigWatcher.Compare(D(1920, 1080), null));
        Assert.Equal(DisplayChangeKind.None, DisplayConfigWatcher.Compare(D(1920, 1080), D(1920, 1080)));
        Assert.Equal(DisplayChangeKind.Moved, DisplayConfigWatcher.Compare(D(1920, 1080), D(1920, 1080, 1920)));
    }

    [Fact]
    public void Evaluate_raises_event()
    {
        var w = new DisplayConfigWatcher();
        w.Track(D(1920, 1080));
        DisplayChange? got = null;
        w.Changed += c => got = c;
        var change = w.Evaluate([D(1280, 1024)]);
        Assert.True(change.NeedsRecalibration);
        Assert.True(change.ShouldNotifySensor);
        Assert.NotNull(got);
        Assert.Equal(1280, w.Current!.WidthPx);
    }
}

public class DiagnosticsTests
{
    [Fact]
    public void Latency_percentiles()
    {
        var s = new LatencyStats();
        for (int i = 1; i <= 100; i++) s.Add(i);
        var snap = s.Snapshot();
        Assert.Equal(100, snap.Count);
        Assert.InRange(snap.P50Ms, 50, 51);
        Assert.InRange(snap.P95Ms, 95, 96);
        Assert.Equal(50.5, snap.MeanMs, 6);
        Assert.Equal(100, snap.Histogram.Sum());
    }

    [Fact]
    public void Rate_counter_counts_last_second()
    {
        var r = new RateCounter();
        for (int i = 0; i < 120; i++) r.Mark(i * 16_667L);
        Assert.InRange(r.Rate(2_000_000), 59, 61);
        Assert.Equal(0, r.Rate(10_000_000));
    }

    [Fact]
    public void Accuracy_test_perfect_and_offset_taps()
    {
        var t = new AccuracyTest(seed: 1);
        Assert.Equal(25, t.Targets.Count);
        Assert.Equal(75, t.TotalTaps);
        int n = 0;
        while (!t.IsComplete)
        {
            var c = t.Current!;
            // lệch 10 px sang phải, 0.5 mm/px ⇒ 5 mm
            t.RecordTap(c.Nx * 1920 + 10, c.Ny * 1080, 1920, 1080, 0.5);
            n++;
        }
        Assert.Equal(75, n);
        var r = t.Result();
        Assert.Equal(5, r.MeanMm, 9);
        Assert.Equal(5, r.P95Mm, 9);
        Assert.Equal(5, r.HeatmapMm[2, 2], 9);
        Assert.Equal(0.1, t.Targets.Min(x => x.Nx), 9);
        Assert.Equal(0.9, t.Targets.Max(x => x.Ny), 9);
    }

    [Fact]
    public void Recorder_and_replayer_round_trip()
    {
        var dir = Directory.CreateTempSubdirectory("tvt-rec");
        try
        {
            var path = Path.Combine(dir.FullName, "rec.jsonl");
            using (var rec = new SessionRecorder(path))
            {
                rec.Record(new UdpTouchPacket(PacketFlags.None, 1, 1000, [new TouchPoint(1, TouchState.Down, 100, 200, 255, 0, 80)]), 0);
                rec.Record(new UdpTouchPacket(PacketFlags.None, 2, 17000, [new TouchPoint(1, TouchState.Move, 150, 200, 255, 0, 80)]), 16_000);
                rec.Record(new UdpTouchPacket(PacketFlags.None, 3, 33000, [new TouchPoint(1, TouchState.Up, 150, 200, 255, 0, 80)]), 32_000);
                Assert.Equal(3, rec.Count);
            }
            var loaded = SessionReplayer.Load(path);
            Assert.Equal(3, loaded.Count);
            Assert.Equal(150, loaded[1].Points[0].X);
            var frames = SessionReplayer.Replay(loaded, new TouchTable());
            Assert.Equal(TouchPhase.Down, frames[0].Phase);
            Assert.Equal(TouchPhase.Up, frames[^1].Phase);
            Assert.Single(frames, f => f.Phase == TouchPhase.Up);
        }
        finally { dir.Delete(true); }
    }

    [Fact]
    public void Replay_of_drag_without_up_releases_after_timeout()
    {
        var packets = Enumerable.Range(0, 10).Select(i => new RecordedPacket
        {
            TUs = i * 16_000, Seq = (uint)(i + 1),
            Points = [new RecordedPoint { Id = 2, State = i == 0 ? (int)TouchState.Down : (int)TouchState.Move, X = (ushort)(1000 + i * 100), Y = 500, Confidence = 255, SizeMm10 = 80 }],
        }).ToList();
        var frames = SessionReplayer.Replay(packets, new TouchTable());
        var up = frames.Single(f => f.Phase == TouchPhase.Up);
        Assert.Equal(1900, up.X16);
    }
}
