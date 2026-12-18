using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using TVTouch.Host.Core.Crypto;
using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Util;
using Xunit;
using static TVTouch.Host.Tests.TestVectors;

namespace TVTouch.Host.Tests;

public class UdpPacketVectorTests
{
    public static IEnumerable<object[]> Valid() => Load("udp_packets.json").GetProperty("valid").EnumerateArray().Select(v => new object[] { v.GetProperty("name").GetString()! });
    public static IEnumerable<object[]> Invalid() => Load("udp_packets.json").GetProperty("invalid").EnumerateArray().Select(v => new object[] { v.GetProperty("name").GetString()! });

    private static JsonElement Case(string section, string name)
        => Load("udp_packets.json").GetProperty(section).EnumerateArray().First(v => v.GetProperty("name").GetString() == name);

    [Theory]
    [MemberData(nameof(Valid))]
    public void Decodes_valid_packet_and_reencodes_identically(string name)
    {
        var v = Case("valid", name);
        var bytes = Hex(v.GetProperty("hex").GetString()!);
        var d = v.GetProperty("decoded");

        Assert.Equal(PacketRejectReason.None, UdpTouchPacket.TryDecode(bytes, out var p));
        Assert.NotNull(p);
        Assert.Equal(d.GetProperty("flags").GetInt32(), (int)p!.Flags);
        Assert.Equal(d.GetProperty("paused").GetBoolean(), p.Paused);
        Assert.Equal(d.GetProperty("calibrating").GetBoolean(), p.Calibrating);
        Assert.Equal(d.GetProperty("heartbeat").GetBoolean(), p.Heartbeat);
        Assert.Equal(d.GetProperty("seq").GetUInt32(), p.Seq);
        Assert.Equal(d.GetProperty("captureTimeUs").GetUInt64(), p.CaptureTimeUs);
        var pts = d.GetProperty("points").EnumerateArray().ToList();
        Assert.Equal(pts.Count, p.Points.Count);
        for (int i = 0; i < pts.Count; i++)
        {
            var e = pts[i];
            var a = p.Points[i];
            Assert.Equal(e.GetProperty("id").GetInt32(), a.Id);
            Assert.Equal(e.GetProperty("state").GetInt32(), (int)a.State);
            Assert.Equal(e.GetProperty("stateName").GetString(), a.State.ToString().ToLowerInvariant());
            Assert.Equal(e.GetProperty("x").GetInt32(), a.X);
            Assert.Equal(e.GetProperty("y").GetInt32(), a.Y);
            Assert.Equal(e.GetProperty("confidence").GetInt32(), a.Confidence);
            Assert.Equal(e.GetProperty("hoverMm").GetInt32(), a.HoverMm);
            Assert.Equal(e.GetProperty("sizeMm10").GetInt32(), a.SizeMm10);
        }
        Assert.Equal(bytes, p.Encode());
    }

    [Theory]
    [MemberData(nameof(Invalid))]
    public void Rejects_invalid_packet_with_expected_reason(string name)
    {
        var v = Case("invalid", name);
        var expected = Enum.Parse<PacketRejectReason>(v.GetProperty("reason").GetString()!, ignoreCase: true);
        Assert.Equal(expected, UdpTouchPacket.TryDecode(Hex(v.GetProperty("hex").GetString()!), out var p));
        Assert.Null(p);
    }
}

public class CryptoSessionVectorTests
{
    public static IEnumerable<object[]> Sessions() => Enumerable.Range(0, Load("crypto_session.json").GetProperty("sessions").GetArrayLength()).Select(i => new object[] { i });

    [Theory]
    [MemberData(nameof(Sessions))]
    public void Derives_keys_transcripts_and_macs(int index)
    {
        var s = Load("crypto_session.json").GetProperty("sessions")[index];
        var secret = Hex(s.GetProperty("pairingSecretHex").GetString()!);
        Assert.Equal(secret, Base64Url.Decode(s.GetProperty("pairingSecretB64u").GetString()!));
        var ns = Hex(s.GetProperty("nonceSensorHex").GetString()!);
        var nh = Hex(s.GetProperty("nonceHostHex").GetString()!);
        Assert.Equal(s.GetProperty("nonceSensorB64u").GetString(), Base64Url.Encode(ns));
        Assert.Equal(s.GetProperty("nonceHostB64u").GetString(), Base64Url.Encode(nh));
        string hostId = s.GetProperty("hostId").GetString()!, deviceId = s.GetProperty("deviceId").GetString()!;

        var keys = SessionKeys.Derive(secret, ns, nh);
        Assert.Equal(s.GetProperty("okmHex").GetString(), ToHex(keys.Okm));
        Assert.Equal(s.GetProperty("tcpKeyHex").GetString(), ToHex(keys.TcpKey));
        Assert.Equal(s.GetProperty("udpKeyHex").GetString(), ToHex(keys.UdpKey));
        Assert.Equal(s.GetProperty("confirmKeyHex").GetString(), ToHex(keys.ConfirmKey));
        Assert.Equal(s.GetProperty("udpSaltHex").GetString(), ToHex(keys.UdpSalt));

        var tS = KeyConfirm.Transcript('S', ns, nh, hostId, deviceId);
        var tH = KeyConfirm.Transcript('H', ns, nh, hostId, deviceId);
        Assert.Equal(s.GetProperty("transcriptSensorHex").GetString(), ToHex(tS));
        Assert.Equal(s.GetProperty("transcriptHostHex").GetString(), ToHex(tH));
        Assert.Equal(s.GetProperty("macSensorB64u").GetString(), Base64Url.Encode(KeyConfirm.ComputeMac(keys.ConfirmKey, tS)));
        Assert.Equal(s.GetProperty("macHostB64u").GetString(), Base64Url.Encode(KeyConfirm.ComputeMac(keys.ConfirmKey, tH)));
        Assert.True(KeyConfirm.Verify(keys.ConfirmKey, tS, Base64Url.Decode(s.GetProperty("macSensorB64u").GetString()!)));
        Assert.False(KeyConfirm.Verify(keys.ConfirmKey, tH, Base64Url.Decode(s.GetProperty("macSensorB64u").GetString()!)));
    }

    [Fact]
    public void Code_pairing_secrets_match()
    {
        foreach (var c in Load("crypto_session.json").GetProperty("codePairing").EnumerateArray())
            Assert.Equal(c.GetProperty("pairingSecretHex").GetString(),
                ToHex(CodePairing.DeriveSecret(c.GetProperty("code").GetString()!, c.GetProperty("hostId").GetString()!)));
    }

    [Fact]
    public void Pairing_uri_parses_and_rebuilds()
    {
        var u = Load("crypto_session.json").GetProperty("pairingUri");
        string uri = u.GetProperty("uri").GetString()!;
        Assert.True(PairingUri.TryParse(uri, out var p));
        Assert.Equal(u.GetProperty("host").GetString(), p!.Host);
        Assert.Equal(u.GetProperty("port").GetInt32(), p.Port);
        Assert.Equal(u.GetProperty("hostId").GetString(), p.HostId);
        Assert.Equal(u.GetProperty("secretHex").GetString(), ToHex(p.Secret));
        Assert.Equal(u.GetProperty("name").GetString(), p.Name);
        Assert.Equal(uri, p.Build());
        Assert.DoesNotContain(Base64Url.Encode(p.Secret), p.ToString());
    }

    [Theory]
    [InlineData("tvtouch://pair?h=192.168.1.20&id=05c87460e907e28f&k=_Pn82gXGHp1gPLi2N_ZV0nfT_Qe_CufDANGDKG_C5g4")]
    [InlineData("tvtouch://pair?h=192.168.1.20:47800&id=05c8&k=_Pn82gXGHp1gPLi2N_ZV0nfT_Qe_CufDANGDKG_C5g4")]
    [InlineData("tvtouch://pair?h=192.168.1.20:47800&id=05c87460e907e28f&k=short")]
    [InlineData("http://pair?h=192.168.1.20:47800")]
    [InlineData("")]
    public void Pairing_uri_rejects_bad_input(string uri) => Assert.False(PairingUri.TryParse(uri, out _));
}

public class AeadVectorTests
{
    public static IEnumerable<object[]> Impls() => [[false], [true]];

    [Theory]
    [MemberData(nameof(Impls))]
    public void Decrypts_udp_datagrams_and_reproduces_them(bool bouncy)
    {
        if (!bouncy && !AeadFactory.DotNetSupported) return;
        var v = Load("udp_encrypted.json");
        using var aead = AeadFactory.Create(Hex(v.GetProperty("udpKeyHex").GetString()!), bouncy);
        var salt = Hex(v.GetProperty("udpSaltHex").GetString()!);
        foreach (var d in v.GetProperty("datagrams").EnumerateArray())
        {
            var dgram = Hex(d.GetProperty("datagramHex").GetString()!);
            var plainHex = d.GetProperty("plainHex").GetString()!;
            Span<byte> nonce = stackalloc byte[12];
            UdpDatagramCodec.BuildNonce(salt, UdpDatagramCodec.PeekSeqForTest(dgram), nonce);
            Assert.Equal(d.GetProperty("nonceHex").GetString(), ToHex(nonce));
            Assert.Equal(PacketRejectReason.None, UdpDatagramCodec.TryOpen(dgram, aead, salt, out var packet));
            Assert.Equal(plainHex, ToHex(packet!.Encode()));
            Assert.Equal(dgram, UdpDatagramCodec.Seal(packet, aead, salt));
        }
    }

    [Theory]
    [MemberData(nameof(Impls))]
    public void Tampered_datagrams_fail_authentication(bool bouncy)
    {
        if (!bouncy && !AeadFactory.DotNetSupported) return;
        var v = Load("udp_encrypted.json");
        using var aead = AeadFactory.Create(Hex(v.GetProperty("udpKeyHex").GetString()!), bouncy);
        var salt = Hex(v.GetProperty("udpSaltHex").GetString()!);
        foreach (var d in v.GetProperty("tampered").EnumerateArray())
            Assert.Equal(PacketRejectReason.Auth, UdpDatagramCodec.TryOpen(Hex(d.GetProperty("datagramHex").GetString()!), aead, salt, out _));
    }

    [Theory]
    [MemberData(nameof(Impls))]
    public void Tcp_frames_decrypt_and_reencrypt(bool bouncy)
    {
        if (!bouncy && !AeadFactory.DotNetSupported) return;
        var v = Load("tcp_frames.json");
        using var aead = AeadFactory.Create(Hex(v.GetProperty("tcpKeyHex").GetString()!), bouncy);
        foreach (var f in v.GetProperty("encrypted").EnumerateArray())
        {
            var frame = Hex(f.GetProperty("frameHex").GetString()!);
            string json = f.GetProperty("json").GetString()!;
            var body = TcpFraming.ReadFrameAsync(new MemoryStream(frame), CancellationToken.None).GetAwaiter().GetResult();
            Assert.True(TcpFraming.TryDecryptBody(aead, body!, out var pt));
            Assert.Equal(json, Encoding.UTF8.GetString(pt));
            var rebuilt = TcpFraming.BuildEncryptedFrame(aead, Encoding.UTF8.GetBytes(json), Hex(f.GetProperty("nonceHex").GetString()!));
            Assert.Equal(frame, rebuilt);

            // Bit lật ⇒ thất bại
            var bad = (byte[])body!.Clone();
            bad[^1] ^= 1;
            Assert.False(TcpFraming.TryDecryptBody(aead, bad, out _));
        }
    }

    [Fact]
    public void Both_aead_implementations_interoperate()
    {
        if (!AeadFactory.DotNetSupported) return;
        var key = Enumerable.Range(0, 32).Select(i => (byte)i).ToArray();
        using var a = new DotNetChaCha(key);
        using var b = new BouncyChaCha(key);
        var nonce = new byte[12]; nonce[3] = 7;
        var pt = Encoding.UTF8.GetBytes("xin chào tivi");
        var ct = new byte[pt.Length]; var tag = new byte[16];
        a.Encrypt(nonce, pt, ct, tag, [1, 2, 3]);
        var back = new byte[pt.Length];
        Assert.True(b.TryDecrypt(nonce, ct, tag, back, [1, 2, 3]));
        Assert.Equal(pt, back);
        Assert.False(b.TryDecrypt(nonce, ct, tag, back, [1, 2, 4]));
    }
}

public class TcpFramingTests
{
    [Fact]
    public void Plaintext_frame_matches_vector_and_parses()
    {
        var p = Load("tcp_frames.json").GetProperty("plaintext")[0];
        string json = p.GetProperty("json").GetString()!;
        var frame = Hex(p.GetProperty("frameHex").GetString()!);
        Assert.Equal(frame, TcpFraming.BuildPlainFrame(Encoding.UTF8.GetBytes(json)));
        var body = TcpFraming.ReadFrameAsync(new MemoryStream(frame), CancellationToken.None).GetAwaiter().GetResult();
        var msg = MessageCodec.Parse<SessionInitMessage>(body!);
        Assert.Equal(1, msg.V);
        Assert.Equal("5f0c6a2e-8b1d-4c3e-9a77-0123456789ab", msg.DeviceId);
        Assert.Equal("known", msg.Pairing);
        // Tuần tự hoá lại tương đương về ngữ nghĩa
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(json), JsonNode.Parse(MessageCodec.SerializeToString(msg))));
    }

    [Fact]
    public void Encrypted_vector_messages_roundtrip_semantically()
    {
        foreach (var f in Load("tcp_frames.json").GetProperty("encrypted").EnumerateArray())
        {
            string json = f.GetProperty("json").GetString()!;
            var msg = MessageCodec.Parse(Encoding.UTF8.GetBytes(json));
            Assert.IsNotType<UnknownMessage>(msg);
            Assert.True(JsonNode.DeepEquals(JsonNode.Parse(json), JsonNode.Parse(MessageCodec.SerializeToString(msg))), json);
        }
    }

    [Fact]
    public async Task Oversized_frame_is_rejected()
    {
        var f = new byte[] { 0x00, 0x10, 0x00, 0x01 }; // 1 048 577
        await Assert.ThrowsAsync<ProtocolException>(() => TcpFraming.ReadFrameAsync(new MemoryStream(f), CancellationToken.None));
    }

    [Fact]
    public async Task Truncated_frame_is_rejected_and_clean_eof_returns_null()
    {
        Assert.Null(await TcpFraming.ReadFrameAsync(new MemoryStream([]), CancellationToken.None));
        await Assert.ThrowsAsync<ProtocolException>(() => TcpFraming.ReadFrameAsync(new MemoryStream([0, 0, 0, 5, 1]), CancellationToken.None));
    }

    [Fact]
    public void Unknown_type_and_unknown_keys_are_tolerated()
    {
        var unk = MessageCodec.Parse(Encoding.UTF8.GetBytes("{\"type\":\"future_thing\",\"id\":9,\"ts\":1,\"x\":2}"));
        Assert.IsType<UnknownMessage>(unk);
        Assert.Equal("future_thing", unk.Type);
        var ping = MessageCodec.Parse<PingMessage>(Encoding.UTF8.GetBytes("{\"type\":\"ping\",\"id\":3,\"ts\":4,\"t1\":5,\"extra\":{\"a\":1}}"));
        Assert.Equal(5, ping.T1);
        Assert.Throws<JsonException>(() => MessageCodec.Parse(Encoding.UTF8.GetBytes("{\"id\":1}")));
    }

    [Fact]
    public void Every_known_type_serializes_with_type_first_and_camelCase()
    {
        var ack = new HelloAckMessage { Id = 2, Ts = 3, UdpPort = 47801, SelectedDisplayId = null, Displays = [new DisplayDescriptor { Id = "d", WidthPx = 1 }] };
        var s = MessageCodec.SerializeToString(ack);
        Assert.StartsWith("{\"type\":\"hello_ack\",\"id\":2,\"ts\":3", s);
        var node = JsonNode.Parse(s)!.AsObject();
        Assert.True(node.ContainsKey("selectedDisplayId"));
        Assert.Null(node["selectedDisplayId"]);
        Assert.True(node.ContainsKey("diagonalInch"));
        Assert.Equal("touch", node["features"]!["inputMode"]!.GetValue<string>());
        Assert.True(node["displays"]![0]!.AsObject().ContainsKey("widthMm"));
    }
}

public class CoordinateVectorTests
{
    [Fact]
    public void Normalization_matches_vectors()
    {
        foreach (var n in Load("coords.json").GetProperty("normalize").EnumerateArray())
            Assert.Equal(n.GetProperty("u16").GetInt32(), Coordinates.ToU16(n.GetProperty("value").GetDouble()));
    }

    [Fact]
    public void Pixel_mapping_matches_vectors()
    {
        foreach (var m in Load("coords.json").GetProperty("mapping").EnumerateArray())
        {
            var b = m.GetProperty("bounds").EnumerateArray().Select(e => e.GetInt32()).ToArray();
            var u = m.GetProperty("u16").EnumerateArray().Select(e => (ushort)e.GetInt32()).ToArray();
            var px = m.GetProperty("px").EnumerateArray().Select(e => e.GetDouble()).ToArray();
            var mapper = new CoordinateMapper(new DisplayInfo("d", "d", b[0], b[1], b[2], b[3], 0, 0, 1, true));
            var (x, y) = mapper.Map(u[0], u[1]);
            Assert.Equal(px[0], x, 9);
            Assert.Equal(px[1], y, 9);
        }
    }

    [Fact]
    public void Calibration_qr_payload_and_layout()
    {
        var c = Load("coords.json").GetProperty("calibQrPayload");
        var corner = Enum.Parse<QrCorner>(c.GetProperty("corner").GetString()!);
        int w = c.GetProperty("widthPx").GetInt32(), h = c.GetProperty("heightPx").GetInt32();
        Assert.Equal(c.GetProperty("payload").GetString(), CalibrationQr.Payload(corner, w, h, c.GetProperty("nonce").GetString()!));

        var layout = CalibrationQr.Layout(3840, 2160, "a1b2c3d4", 0.12);
        double s = 0.12 * 2160, m = 0.02 * 2160;
        Assert.Equal((m, m), (layout[0].X, layout[0].Y));
        Assert.Equal((3840 - m - s, m), (layout[1].X, layout[1].Y));
        Assert.Equal((3840 - m - s, 2160 - m - s), (layout[2].X, layout[2].Y));
        Assert.Equal((m, 2160 - m - s), (layout[3].X, layout[3].Y));
        Assert.All(layout, q => Assert.Equal(s, q.Side, 9));
        Assert.Equal("TVT1:BL:3840x2160:a1b2c3d4", layout[3].Payload);
    }

    [Fact]
    public void Contact_size_and_mm_conversion()
    {
        // 55" 16:9 ở 1920×1080 ⇒ ~0.634 mm/px
        var mapper = new CoordinateMapper(new DisplayInfo("d", "tv", 0, 0, 1920, 1080, 0, 0, 1, false), 55);
        Assert.Equal("inch", mapper.PhysicalSizeSource);
        Assert.InRange(mapper.WidthMm, 1215, 1220);
        Assert.InRange(mapper.ContactDiameterPx(120), 18.5, 19.5);
        var edid = new CoordinateMapper(new DisplayInfo("d", "tv", 0, 0, 1920, 1080, 1210, 680, 1, false));
        Assert.Equal("edid", edid.PhysicalSizeSource);
        var fallback = new CoordinateMapper(new DisplayInfo("d", "tv", 0, 0, 1920, 1080, 0, 0, 2, false));
        Assert.Equal("fallback96dpi", fallback.PhysicalSizeSource);
        Assert.Equal(25.4 / 192, fallback.MmPerPx, 9);
    }
}

public class ClockSyncTests
{
    [Fact]
    public void Best_offset_matches_vector()
    {
        var v = Load("clock_sync.json");
        var cs = new ClockSync();
        foreach (var s in v.GetProperty("samples").EnumerateArray())
        {
            var sample = new ClockSample(s.GetProperty("t1").GetInt64(), s.GetProperty("t2").GetInt64(), s.GetProperty("t3").GetInt64(), s.GetProperty("t4").GetInt64());
            Assert.Equal(s.GetProperty("offsetUs").GetDouble(), sample.OffsetUs, 6);
            Assert.Equal(s.GetProperty("rttUs").GetInt64(), sample.RttUs);
            cs.Add(sample.T1, sample.T2, sample.T3, sample.T4);
        }
        Assert.Equal(v.GetProperty("bestOffsetUs").GetDouble(), cs.OffsetUs!.Value, 6);
    }

    [Fact]
    public void Keeps_only_last_8_samples()
    {
        var cs = new ClockSync();
        cs.Add(0, 100, 100, 10); // rtt 10, offset 95
        for (int i = 1; i <= 8; i++) cs.Add(i * 1000, i * 1000 + 50, i * 1000 + 50, i * 1000 + 100); // rtt 100
        Assert.Equal(8, cs.Count);
        Assert.Equal(100, cs.BestRttUs);
    }
}

public class TouchConfigDefaultsTests
{
    [Fact]
    public void Defaults_equal_shared_vector_exactly()
    {
        var expected = JsonNode.Parse(File.ReadAllText(Path.Combine(Dir, "touch_config_defaults.json")))!.AsObject();
        var actual = new TouchConfig().ToJsonObject();
        Assert.Equal(expected.Select(kv => kv.Key).OrderBy(k => k), actual.Select(kv => kv.Key).OrderBy(k => k));
        foreach (var (key, value) in expected)
        {
            var a = actual[key]!;
            switch (value!.GetValueKind())
            {
                case JsonValueKind.Number:
                    Assert.True(a.GetValueKind() == JsonValueKind.Number, key);
                    Assert.Equal(value.GetValue<double>(), a.GetValue<double>(), 12);
                    break;
                default:
                    Assert.True(JsonNode.DeepEquals(value, a), key);
                    break;
            }
        }
    }

    [Fact]
    public void Partial_merge_keeps_missing_keys_and_ignores_unknown()
    {
        var c = new TouchConfig().Merge(JsonNode.Parse("{\"hostReleaseTimeoutMs\":200,\"bogus\":1,\"fastMode\":true}")!.AsObject());
        Assert.Equal(200, c.HostReleaseTimeoutMs);
        Assert.True(c.FastMode);
        Assert.Equal(16, c.HostReupdateMs);
        Assert.Throws<JsonException>(() => new TouchConfig().Merge(JsonNode.Parse("{\"fastMode\":\"yes\"}")!.AsObject()));
        Assert.Equal(250, new TouchConfig { HostReleaseTimeoutMs = 10_000 }.EffectiveReleaseTimeoutMs);
    }
}
