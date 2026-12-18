using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Touch;
using Xunit;

namespace TVTouch.Host.Tests;

public class TouchTableTests
{
    private uint _seq;
    private UdpTouchPacket P(params TouchPoint[] pts) => new(PacketFlags.None, ++_seq, 1000 + _seq, pts);
    private static TouchPoint Pt(byte id, TouchState s, ushort x = 100, ushort y = 200) => new(id, s, x, y, 200, 255, 120);
    private static string S(IEnumerable<TouchFrame> f) => string.Join(" ", f.Select(x => $"{x.Id}{x.Phase switch { TouchPhase.Down => 'D', TouchPhase.Update => 'M', TouchPhase.Up => 'U', _ => 'H' }}{(x.Synthetic ? "*" : "")}"));

    [Fact]
    public void Down_move_up_sequence()
    {
        var t = new TouchTable();
        Assert.Equal("0D", S(t.Process(P(Pt(0, TouchState.Down)), 0)));
        Assert.Equal("0M", S(t.Process(P(Pt(0, TouchState.Move, 110)), 16_000)));
        Assert.Equal("0U", S(t.Process(P(Pt(0, TouchState.Up, 120)), 32_000)));
    }

    [Fact]
    public void Full_sequence_event_order_with_two_fingers()
    {
        var t = new TouchTable();
        var all = new List<TouchFrame>();
        all.AddRange(t.Process(P(Pt(0, TouchState.Down)), 0));
        all.AddRange(t.Process(P(Pt(0, TouchState.Move, 110), Pt(1, TouchState.Down, 500)), 16_000));
        all.AddRange(t.Process(P(Pt(0, TouchState.Move, 120), Pt(1, TouchState.Move, 510)), 32_000));
        all.AddRange(t.Process(P(Pt(1, TouchState.Move, 520)), 48_000)); // 0 vắng ⇒ Up
        all.AddRange(t.Process(P(Pt(1, TouchState.Up, 530)), 64_000));
        Assert.Equal(
            [(0, TouchPhase.Down), (0, TouchPhase.Update), (1, TouchPhase.Down), (0, TouchPhase.Update), (1, TouchPhase.Update), (0, TouchPhase.Up), (1, TouchPhase.Update), (1, TouchPhase.Up)],
            all.Select(f => ((int)f.Id, f.Phase)).ToArray());
    }

    [Fact]
    public void Missing_point_is_released_at_last_position()
    {
        var t = new TouchTable();
        t.Process(P(Pt(3, TouchState.Down, 1000, 2000)), 0);
        t.Process(P(Pt(3, TouchState.Move, 1100, 2100)), 16_000);
        var f = t.Process(P(), 32_000);
        var up = Assert.Single(f);
        Assert.Equal(TouchPhase.Up, up.Phase);
        Assert.Equal((1100, 2100), (up.X16, up.Y16));
    }

    [Fact]
    public void Explicit_up_uses_last_sent_position()
    {
        var t = new TouchTable();
        t.Process(P(Pt(0, TouchState.Down, 1000)), 0);
        var up = Assert.Single(t.Process(P(Pt(0, TouchState.Up, 5000)), 16_000));
        Assert.Equal(1000, up.X16);
    }

    [Fact]
    public void Up_repeated_in_three_packets_yields_one_up()
    {
        var t = new TouchTable();
        t.Process(P(Pt(0, TouchState.Down)), 0);
        var a = t.Process(P(Pt(0, TouchState.Up)), 16_000);
        var b = t.Process(P(Pt(0, TouchState.Up)), 32_000);
        var c = t.Process(P(Pt(0, TouchState.Up)), 48_000);
        Assert.Equal(TouchPhase.Up, Assert.Single(a).Phase);
        Assert.Empty(b);
        Assert.Empty(c);
    }

    [Fact]
    public void Move_without_down_synthesizes_down_and_down_twice_is_update()
    {
        var t = new TouchTable();
        Assert.Equal(TouchPhase.Down, Assert.Single(t.Process(P(Pt(5, TouchState.Move)), 0)).Phase);
        Assert.Equal(TouchPhase.Update, Assert.Single(t.Process(P(Pt(5, TouchState.Down)), 16_000)).Phase);
    }

    [Fact]
    public void Paused_flag_releases_everything_and_ignores_points()
    {
        var t = new TouchTable();
        t.Process(P(Pt(0, TouchState.Down), Pt(1, TouchState.Down)), 0);
        var f = t.Process(new UdpTouchPacket(PacketFlags.Paused, ++_seq, 0, [Pt(2, TouchState.Down)]), 16_000);
        Assert.Equal([(0, TouchPhase.Up), (1, TouchPhase.Up)], f.Select(x => ((int)x.Id, x.Phase)).ToArray());
        Assert.Equal(0, t.HeldCount);
    }

    [Fact]
    public void Reupdate_every_16ms_then_release_at_250ms()
    {
        var t = new TouchTable(250, 16);
        t.Process(P(Pt(0, TouchState.Down)), 0);
        var events = new List<(long T, TouchFrame F)>();
        for (long us = 1000; us <= 300_000; us += 1000)
            foreach (var f in t.Tick(us)) events.Add((us, f));
        var updates = events.Where(e => e.F.Phase == TouchPhase.Update).ToList();
        Assert.All(updates, u => Assert.True(u.F.Synthetic));
        Assert.Equal(16_000, updates[0].T);
        Assert.Equal(15, updates.Count); // 16, 32, ..., 240 ms
        var up = Assert.Single(events, e => e.F.Phase == TouchPhase.Up);
        Assert.Equal(250_000, up.T);
        Assert.Equal(0, t.HeldCount);
        Assert.Empty(t.Tick(400_000));
    }

    [Fact]
    public void Heartbeats_keep_nothing_held_but_count_as_valid()
    {
        var t = new TouchTable();
        t.Process(P(Pt(0, TouchState.Down)), 0);
        var f = t.Process(new UdpTouchPacket(PacketFlags.Heartbeat, ++_seq, 0, []), 100_000);
        Assert.Equal(TouchPhase.Up, Assert.Single(f).Phase);
    }

    [Fact]
    public void Hover_for_held_point_releases_then_hovers()
    {
        var t = new TouchTable();
        t.Process(P(Pt(0, TouchState.Down)), 0);
        var f = t.Process(P(Pt(0, TouchState.Hover, 300)), 16_000);
        Assert.Equal([TouchPhase.Up, TouchPhase.Hover], f.Select(x => x.Phase).ToArray());
        Assert.False(t.HeldCount > 0);
        Assert.True(t.HasActivity);
        Assert.Empty(t.Tick(200_000));
        t.Tick(270_000);
        Assert.False(t.HasActivity);
    }

    [Fact]
    public void Release_all_emits_up_for_every_held_point()
    {
        var t = new TouchTable();
        t.Process(P(Pt(0, TouchState.Down), Pt(9, TouchState.Down)), 0);
        Assert.Equal(2, t.ReleaseAll("test").Count(f => f.Phase == TouchPhase.Up));
        Assert.Empty(t.ReleaseAll("again"));
    }
}
