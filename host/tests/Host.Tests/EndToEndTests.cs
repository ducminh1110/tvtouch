using System.Net;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Gestures;
using TVTouch.Host.Core.Injection;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Pairing;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;
using TVTouch.Host.Core.Touch;
using TVTouch.Host.Core.Util;
using Xunit;

namespace TVTouch.Host.Tests;

/// <summary>Host chạy trong tiến trình trên loopback với cổng tạm, injector giả và kho thiết bị trong bộ nhớ.</summary>
internal sealed class TestHost : IAsyncDisposable
{
    public const string HostId = "0123456789abcdef";
    private readonly CancellationTokenSource _cts = new();
    private readonly Task _pipelineTask;

    public TestHost(bool requireApproval = true, Func<string, CancellationToken, Task<bool>>? approval = null)
    {
        Store = new PairedDeviceStore(null, new FilePermissionSecretProtector());
        Pairing = new PairingManager(HostId, "PC phòng khách", Store, SystemClock.Instance)
        {
            ApprovalCallback = approval ?? ((_, _) => Task.FromResult(true)),
        };
        Injector = new FakeInjector();
        var display = StaticDisplayProvider.Default1080p;
        Displays = new StaticDisplayProvider(display);
        var mapper = new CoordinateMapper(display);
        Pipeline = new InputPipeline(new TouchTable(250, 16, mapper), new GestureRecognizer(GestureMap.Defaults()), Injector, SystemClock.Instance);
        Server = new HostServer(new HostServerOptions
        {
            TcpPort = 0, UdpPort = 0, BindAddresses = [IPAddress.Loopback],
            HandshakeTimeout = TimeSpan.FromSeconds(5),
        }, Pairing, Displays, Pipeline, new HostRuntimeState());
        Server.Start();
        _pipelineTask = Task.Run(() => Pipeline.RunAsync(_cts.Token));
    }

    public PairedDeviceStore Store { get; }
    public PairingManager Pairing { get; }
    public FakeInjector Injector { get; }
    public StaticDisplayProvider Displays { get; }
    public InputPipeline Pipeline { get; }
    public HostServer Server { get; }
    public IPEndPoint Endpoint => Server.TcpEndpoints.Single();

    /// <summary>URI QR hiện tại (như mã QR trên màn Home).</summary>
    public PairingUri QrUri => Pairing.BuildUri("127.0.0.1", Endpoint.Port);

    /// <summary>Ghép QR rồi kết nối lại bằng "known" — trả Sensor đang chạy.</summary>
    public async Task<SimulatedSensor> PairAndConnectAsync(string? deviceId = null)
    {
        var uri = PairingUri.TryParse(QrUri.Build(), out var parsed) ? parsed! : throw new InvalidOperationException("bad uri");
        var sensor = deviceId is null ? new SimulatedSensor() : new SimulatedSensor { DeviceId = deviceId };
        var r = await sensor.ConnectAsync(Endpoint, "qr", uri.Secret);
        Assert.True(r.Ok, $"pairing failed: {r.ErrorCode} {r.ByeReason}");
        return sensor;
    }

    public async Task<bool> WaitForAsync(Func<bool> condition, int timeoutMs = 3000)
    {
        var deadline = Environment.TickCount64 + timeoutMs;
        while (Environment.TickCount64 < deadline)
        {
            if (condition()) return true;
            await Task.Delay(5);
        }
        return condition();
    }

    public async ValueTask DisposeAsync()
    {
        await Server.DisposeAsync();
        _cts.Cancel();
        try { await _pipelineTask; } catch (OperationCanceledException) { }
        Pipeline.Dispose();
    }
}

public sealed class EndToEndTests
{
    private static TouchPoint P(byte id, TouchState s, double x, double y)
        => new(id, s, Coordinates.ToU16(x), Coordinates.ToU16(y), 200, 0, 80);

    [Fact]
    public async Task QrPairing_Hello_TouchSequence_ReachesInjectorInOrder()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        Assert.True(host.Store.Contains(sensor.DeviceId));
        Assert.Equal(TestHost.HostId, sensor.HostId);

        await sensor.SendTouchAsync(P(1, TouchState.Down, 0.25, 0.5));
        await Task.Delay(20);
        await sensor.SendTouchAsync(P(1, TouchState.Move, 0.30, 0.5));
        await Task.Delay(20);
        await sensor.SendTouchAsync(P(1, TouchState.Move, 0.35, 0.5));
        await Task.Delay(20);
        for (int i = 0; i < 3; i++) await sensor.SendTouchAsync(P(1, TouchState.Up, 0.35, 0.5));

        Assert.True(await host.WaitForAsync(() => host.Injector.AllContacts.Any(c => c.Phase == ContactPhase.Up)));
        await Task.Delay(100);
        var phases = host.Injector.AllContacts.Where(c => c.Id == 1).Select(c => c.Phase).ToList();
        Assert.Equal(ContactPhase.Down, phases[0]);
        Assert.Equal(ContactPhase.Up, phases[^1]);
        Assert.Single(phases, p => p == ContactPhase.Down);
        Assert.Single(phases, p => p == ContactPhase.Up);
        Assert.Contains(ContactPhase.Update, phases);

        var down = host.Injector.AllContacts.First(c => c.Phase == ContactPhase.Down);
        Assert.Equal(0.25 * 1920, down.X, 1.0);
        Assert.Equal(0.5 * 1080, down.Y, 1.0);
        var up = host.Injector.AllContacts.Last();
        Assert.Equal(0.35 * 1920, up.X, 1.0);
    }

    [Fact]
    public async Task QrOffer_IsOneTime_SecondUseRejected()
    {
        await using var host = new TestHost();
        var uri = host.QrUri;
        await using var s1 = new SimulatedSensor();
        Assert.True((await s1.ConnectAsync(host.Endpoint, "qr", uri.Secret)).Ok);
        await using var s2 = new SimulatedSensor();
        var r2 = await s2.ConnectAsync(host.Endpoint, "qr", uri.Secret);
        Assert.False(r2.Ok); // QR đã xoay: khoá khác ⇒ key_confirm sai, Host đóng
    }

    [Fact]
    public async Task KnownDevice_Reconnects_WithStoredSecret()
    {
        await using var host = new TestHost();
        var uri = host.QrUri;
        var deviceId = Guid.NewGuid().ToString();
        byte[] secret;
        await using (var s1 = new SimulatedSensor { DeviceId = deviceId })
        {
            var r = await s1.ConnectAsync(host.Endpoint, "qr", uri.Secret);
            Assert.True(r.Ok);
            secret = r.NewSecret!;
        }
        await using var s2 = new SimulatedSensor { DeviceId = deviceId };
        var r2 = await s2.ConnectAsync(host.Endpoint, "known", secret);
        Assert.True(r2.Ok);
        Assert.NotNull(r2.HelloAck);
        Assert.Single(r2.HelloAck!.Displays);
        Assert.Equal(1920, r2.HelloAck.Displays[0].WidthPx);
    }

    [Fact]
    public async Task UnknownDevice_IsRejected()
    {
        await using var host = new TestHost();
        await using var s = new SimulatedSensor();
        var r = await s.ConnectAsync(host.Endpoint, "known", new byte[32]);
        Assert.False(r.Ok);
        Assert.Equal(ErrorCodes.UnknownDevice, r.ErrorCode);
    }

    [Fact]
    public async Task CodePairing_Approved_CompletesWithPending()
    {
        string? askedName = null;
        await using var host = new TestHost(approval: (name, _) => { askedName = name; return Task.FromResult(true); });
        var code = host.Pairing.CurrentCode;
        await using var s = new SimulatedSensor { DeviceName = "iPhone «Bình»" };
        var r = await s.ConnectAsync(host.Endpoint, "code", CodePairing.DeriveSecret(code, TestHost.HostId));
        Assert.True(r.Ok, r.ErrorCode);
        Assert.True(r.SawPairPending);
        Assert.NotNull(r.NewSecret);
        Assert.Equal("iPhone «Bình»", askedName);
        Assert.NotEqual(code, host.Pairing.CurrentCode); // mã xoay sau khi dùng
    }

    [Fact]
    public async Task CodePairing_Denied_GetsByeDenied()
    {
        await using var host = new TestHost(approval: (_, _) => Task.FromResult(false));
        var code = host.Pairing.CurrentCode;
        await using var s = new SimulatedSensor();
        var r = await s.ConnectAsync(host.Endpoint, "code", CodePairing.DeriveSecret(code, TestHost.HostId));
        Assert.False(r.Ok);
        Assert.Equal("denied", r.ByeReason);
        Assert.False(host.Store.Contains(s.DeviceId));
    }

    [Fact]
    public async Task CodePairing_WrongCodes_AreRateLimited()
    {
        await using var host = new TestHost();
        var right = host.Pairing.CurrentCode;
        var wrong = right == "000000" ? "111111" : "000000";
        for (int i = 0; i < 3; i++)
        {
            await using var s = new SimulatedSensor();
            var r = await s.ConnectAsync(host.Endpoint, "code", CodePairing.DeriveSecret(wrong, TestHost.HostId));
            Assert.False(r.Ok);
            Assert.Null(r.ErrorCode is ErrorCodes.RateLimited ? "limited too early" : null);
        }
        Assert.True(await host.WaitForAsync(() => host.Pairing.Limiter.IsLimited(SystemClock.Instance.NowUs)));
        await using var s4 = new SimulatedSensor();
        var r4 = await s4.ConnectAsync(host.Endpoint, "code", CodePairing.DeriveSecret(right, TestHost.HostId));
        Assert.False(r4.Ok);
        Assert.Equal(ErrorCodes.RateLimited, r4.ErrorCode);
        Assert.Equal(right, host.Pairing.CurrentCode); // mã sai không làm xoay mã
    }

    [Fact]
    public async Task SensorKilledMidDrag_AllReleasedWithin250ms()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        await sensor.SendTouchAsync(P(3, TouchState.Down, 0.5, 0.5));
        for (int i = 1; i <= 5; i++)
        {
            await Task.Delay(16);
            await sensor.SendTouchAsync(P(3, TouchState.Move, 0.5 + i * 0.01, 0.5));
        }
        Assert.True(await host.WaitForAsync(() => host.Injector.AllContacts.Any(c => c.Phase == ContactPhase.Down)));
        long killed = Environment.TickCount64;
        sensor.Kill();
        Assert.True(await host.WaitForAsync(() => host.Injector.AllContacts.Any(c => c.Phase == ContactPhase.Up), 1000));
        long elapsed = Environment.TickCount64 - killed;
        Assert.True(elapsed <= 300, $"released after {elapsed} ms"); // 250 ms + dung sai lịch luồng
        // trong lúc giữ phải có cập nhật lặp lại (re-update) và Up cuối cùng ở vị trí cuối
        var up = host.Injector.AllContacts.Last(c => c.Phase == ContactPhase.Up);
        Assert.Equal(0.55 * 1920, up.X, 1.0);
    }

    [Fact]
    public async Task ReplayedAndTamperedDatagrams_AreDropped()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        var d1 = sensor.SealWithSeq(100, P(1, TouchState.Down, 0.1, 0.1));
        await sensor.SendRawUdpAsync(d1);
        var session = host.Server.RunningSessions.Single();
        Assert.True(await host.WaitForAsync(() => session.Counters.Accepted == 1));
        await sensor.SendRawUdpAsync(d1); // phát lại
        var tampered = sensor.SealWithSeq(101, P(1, TouchState.Move, 0.2, 0.1));
        tampered[^1] ^= 0x01;
        await sensor.SendRawUdpAsync(tampered);
        await sensor.SendRawUdpAsync([1, 2, 3]);
        var global = host.Server.Udp.Counters;
        Assert.True(await host.WaitForAsync(() => global.AuthFailures >= 1 && global.Malformed >= 1 && session.Counters.OutOfOrder >= 1));
        await Task.Delay(50);
        Assert.Equal(1, session.Counters.Accepted);
        Assert.Equal(1, session.Counters.OutOfOrder);
        Assert.Equal(1, global.AuthFailures);
    }

    [Fact]
    public async Task PausedFlag_ReleasesAll()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        await sensor.SendTouchAsync(P(1, TouchState.Down, 0.1, 0.1), P(2, TouchState.Down, 0.9, 0.9));
        Assert.True(await host.WaitForAsync(() => host.Injector.AllContacts.Count(c => c.Phase == ContactPhase.Down) == 2));
        await sensor.SendPacketAsync(PacketFlags.Paused);
        Assert.True(await host.WaitForAsync(() => host.Injector.AllContacts.Count(c => c.Phase == ContactPhase.Up) == 2, 200));
    }

    [Fact]
    public async Task PingPong_FeedsClockSync()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        var session = host.Server.RunningSessions.Single();
        // ping đầu tiên được gửi ngay khi phiên chạy; chờ ≥1 mẫu
        Assert.True(await host.WaitForAsync(() => session.Clock.Count >= 1, 4000));
        Assert.InRange(session.Clock.OffsetUs!.Value, SimulatedSensor.SensorClockSkewUs - 20_000, SimulatedSensor.SensorClockSkewUs + 20_000);
    }

    [Fact]
    public async Task Reconnect_ReplacesOldSession()
    {
        await using var host = new TestHost();
        var deviceId = Guid.NewGuid().ToString();
        var r1Sensor = new SimulatedSensor { DeviceId = deviceId };
        var r1 = await r1Sensor.ConnectAsync(host.Endpoint, "qr", host.QrUri.Secret);
        Assert.True(r1.Ok);
        await using var s2 = new SimulatedSensor { DeviceId = deviceId };
        Assert.True((await s2.ConnectAsync(host.Endpoint, "known", r1.NewSecret!)).Ok);
        Assert.True(await r1Sensor.WaitClosedAsync(TimeSpan.FromSeconds(3)));
        Assert.True(await host.WaitForAsync(() => host.Server.Sessions.Count == 1));
        await r1Sensor.DisposeAsync();
    }

    [Fact]
    public async Task Revoke_ClosesSession()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        Assert.True(host.Pairing.Revoke(sensor.DeviceId));
        Assert.True(await sensor.WaitClosedAsync(TimeSpan.FromSeconds(3)));
        Assert.False(host.Store.Contains(sensor.DeviceId));
    }

    [Fact]
    public async Task UnknownMessageType_IsIgnored_SessionSurvives()
    {
        await using var host = new TestHost();
        await using var sensor = await host.PairAndConnectAsync();
        await sensor.SendAsync(new UnknownMessage("future_feature"));
        await sensor.SendAsync(new StateMessage { State = "running" });
        await Task.Delay(100);
        Assert.Single(host.Server.RunningSessions);
    }

    [Fact]
    public async Task Logs_NeverContainSecrets()
    {
        await using var host = new TestHost();
        var uri = host.QrUri;
        var code = host.Pairing.CurrentCode;
        await using var sensor = new SimulatedSensor();
        var r = await sensor.ConnectAsync(host.Endpoint, "qr", uri.Secret);
        Assert.True(r.Ok);
        await Task.Delay(50);
        var forbidden = new[] { Base64Url.Encode(uri.Secret), Base64Url.Encode(r.NewSecret!), Convert.ToHexString(uri.Secret), Convert.ToBase64String(uri.Secret) };
        foreach (var line in CaptureSink.Instance.Lines)
            foreach (var f in forbidden)
                Assert.DoesNotContain(f, line, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(CaptureSink.Instance.Lines, l => l.Contains("code=" + code));
    }
}
