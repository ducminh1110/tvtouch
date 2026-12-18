using System.Net;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;
using Xunit;

namespace TVTouch.Host.Tests;

public class UdpFuzzTests
{
    private sealed class Target : IUdpSessionTarget
    {
        public Target(byte[] key, byte[] salt) { UdpAead = AeadFactory.Create(key); _salt = salt; }
        private readonly byte[] _salt;
        public IAead UdpAead { get; }
        public ReadOnlySpan<byte> UdpSalt => _salt;
        public uint LastSeq { get; set; }
        public UdpCounters Counters { get; } = new();
        public int Packets;
        public void OnTouchPacket(UdpTouchPacket packet) => Packets++;
    }

    [Fact]
    public void Random_and_mutated_datagrams_never_throw()
    {
        var key = new byte[32]; new Random(1).NextBytes(key);
        var salt = new byte[] { 1, 2, 3, 4 };
        var target = new Target(key, salt);
        var src = IPAddress.Parse("192.168.1.50");
        var rx = new UdpReceiver(ip => ip.Equals(src) ? [target] : []);
        var rnd = new Random(12345);

        // Gói hợp lệ làm hạt giống cho đột biến
        var seeds = new List<byte[]>();
        for (uint s = 1; s <= 20; s++)
        {
            var pts = Enumerable.Range(0, rnd.Next(0, 11)).Select(i => new TouchPoint((byte)i, (TouchState)rnd.Next(0, 4), (ushort)rnd.Next(), (ushort)rnd.Next(), 200, 255, 100)).ToArray();
            seeds.Add(UdpDatagramCodec.Seal(new UdpTouchPacket(PacketFlags.None, s, (ulong)s * 16_000, pts), target.UdpAead, salt));
        }

        const int iterations = 120_000;
        for (int i = 0; i < iterations; i++)
        {
            byte[] d;
            switch (i % 4)
            {
                case 0:
                    d = new byte[rnd.Next(0, 300)];
                    rnd.NextBytes(d);
                    if (d.Length >= 3 && rnd.Next(2) == 0) { d[0] = 0x54; d[1] = 0x54; d[2] = 1; }
                    break;
                case 1:
                    d = (byte[])seeds[rnd.Next(seeds.Count)].Clone();
                    for (int k = rnd.Next(1, 4); k > 0; k--) d[rnd.Next(d.Length)] ^= (byte)(1 << rnd.Next(8));
                    break;
                case 2:
                    var s = seeds[rnd.Next(seeds.Count)];
                    d = s.AsSpan(0, rnd.Next(0, s.Length + 1)).ToArray();
                    break;
                default:
                    var pts = Enumerable.Range(0, rnd.Next(0, 11)).Select(_ => new TouchPoint((byte)rnd.Next(0, 12), (TouchState)rnd.Next(0, 5), (ushort)rnd.Next(), (ushort)rnd.Next(), 1, 1, 1)).ToArray();
                    // Bản rõ có thể sai (id trùng, state > 3) nhưng được mã hoá hợp lệ ⇒ kiểm tra giải mã-rồi-từ chối
                    var raw = new UdpTouchPacket(PacketFlags.None, (uint)rnd.Next(), 0, pts).Encode();
                    var dg = new byte[raw.Length + 16];
                    raw.AsSpan(0, 8).CopyTo(dg);
                    Span<byte> nonce = stackalloc byte[12];
                    UdpDatagramCodec.BuildNonce(salt, BitConverter.ToUInt32(raw, 4), nonce);
                    target.UdpAead.Encrypt(nonce, raw.AsSpan(8), dg.AsSpan(8, raw.Length - 8), dg.AsSpan(raw.Length, 16), raw.AsSpan(0, 8));
                    d = dg;
                    break;
            }
            rx.ProcessDatagram(d, rnd.Next(10) == 0 ? IPAddress.Parse("10.0.0.9") : src);
        }

        Assert.Equal(iterations, rx.Counters.Received);
        Assert.True(rx.Counters.Malformed > 0);
        Assert.True(rx.Counters.AuthFailures > 0);
        Assert.True(rx.Counters.UnknownSource > 0);
    }

    [Fact]
    public void Replayed_and_old_sequence_numbers_are_dropped()
    {
        var key = new byte[32]; key[0] = 9;
        var salt = new byte[] { 9, 9, 9, 9 };
        var target = new Target(key, salt);
        var src = IPAddress.Loopback;
        var rx = new UdpReceiver(_ => [target]);
        byte[] D(uint seq) => UdpDatagramCodec.Seal(new UdpTouchPacket(PacketFlags.Heartbeat, seq, 0, []), target.UdpAead, salt);
        rx.ProcessDatagram(D(1), src);
        rx.ProcessDatagram(D(1), src);
        rx.ProcessDatagram(D(5), src);
        rx.ProcessDatagram(D(3), src);
        Assert.Equal(2, target.Packets);
        Assert.Equal(2, rx.Counters.OutOfOrder);
        Assert.Equal(3, rx.Counters.Lost);
    }
}
