using System.Text.Json;
using System.Text.Json.Serialization;
using Serilog;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Touch;

namespace TVTouch.Host.Core.Diagnostics;

/// <summary>Một dòng JSONL của bản ghi phiên: thời điểm nhận (µs Host) + gói đã giải mã.</summary>
public sealed class RecordedPacket
{
    /// <summary>µs Host khi nhận.</summary>
    public long TUs { get; set; }
    /// <summary>Cờ.</summary>
    public int Flags { get; set; }
    /// <summary>seq.</summary>
    public uint Seq { get; set; }
    /// <summary>captureTimeUs.</summary>
    public ulong CaptureTimeUs { get; set; }
    /// <summary>Điểm.</summary>
    public List<RecordedPoint> Points { get; set; } = [];

    /// <summary>Tạo từ gói.</summary>
    public static RecordedPacket From(UdpTouchPacket p, long tUs) => new()
    {
        TUs = tUs, Flags = (int)p.Flags, Seq = p.Seq, CaptureTimeUs = p.CaptureTimeUs,
        Points = p.Points.Select(x => new RecordedPoint
        {
            Id = x.Id, State = (int)x.State, X = x.X, Y = x.Y, Confidence = x.Confidence, HoverMm = x.HoverMm, SizeMm10 = x.SizeMm10,
        }).ToList(),
    };

    /// <summary>Đổi lại thành gói.</summary>
    public UdpTouchPacket ToPacket() => new((PacketFlags)Flags, Seq, CaptureTimeUs,
        Points.Select(x => new TouchPoint((byte)x.Id, (TouchState)x.State, x.X, x.Y, (byte)x.Confidence, (byte)x.HoverMm, x.SizeMm10)).ToArray());
}

/// <summary>Điểm trong bản ghi.</summary>
public sealed class RecordedPoint
{
    /// <summary>id.</summary>
    public int Id { get; set; }
    /// <summary>state.</summary>
    public int State { get; set; }
    /// <summary>x.</summary>
    public ushort X { get; set; }
    /// <summary>y.</summary>
    public ushort Y { get; set; }
    /// <summary>confidence.</summary>
    public int Confidence { get; set; }
    /// <summary>hoverMm.</summary>
    public int HoverMm { get; set; }
    /// <summary>sizeMm10.</summary>
    public ushort SizeMm10 { get; set; }
}

/// <summary>Ghi gói đã giải mã thành JSONL (spec 9.1 "test phát lại"). Không chứa khoá/bí mật. An toàn đa luồng.</summary>
public sealed class SessionRecorder : IDisposable
{
    internal static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.Never,
    };

    private readonly StreamWriter _writer;
    private readonly object _lock = new();

    /// <summary>Mở tệp ghi.</summary>
    public SessionRecorder(string path)
    {
        Path = path;
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(System.IO.Path.GetFullPath(path))!);
        _writer = new StreamWriter(path, append: false) { AutoFlush = false };
        Log.ForContext<SessionRecorder>().Information("Recording session to {Path}", path);
    }

    /// <summary>Đường dẫn.</summary>
    public string Path { get; }
    /// <summary>Số gói đã ghi.</summary>
    public int Count { get; private set; }

    /// <summary>Ghi một gói.</summary>
    public void Record(UdpTouchPacket packet, long tUs)
    {
        var line = JsonSerializer.Serialize(RecordedPacket.From(packet, tUs), JsonOptions);
        lock (_lock)
        {
            _writer.WriteLine(line);
            Count++;
        }
    }

    /// <inheritdoc />
    public void Dispose()
    {
        lock (_lock) _writer.Dispose();
    }
}

/// <summary>
/// Phát lại bản ghi vào <see cref="TouchTable"/> với đồng hồ ảo: giữa các gói gọi <see cref="TouchTable.Tick"/>
/// mỗi <c>tickMs</c> để tái hiện cả phát lại UPDATE và tự nhả 250 ms.
/// </summary>
public static class SessionReplayer
{
    /// <summary>Đọc tệp JSONL.</summary>
    public static IReadOnlyList<RecordedPacket> Load(string path)
        => File.ReadLines(path).Where(l => !string.IsNullOrWhiteSpace(l))
            .Select(l => JsonSerializer.Deserialize<RecordedPacket>(l, SessionRecorder.JsonOptions)!).ToList();

    /// <summary>Phát lại, trả toàn bộ sự kiện theo thứ tự.</summary>
    public static IReadOnlyList<TouchFrame> Replay(IEnumerable<RecordedPacket> packets, TouchTable table, int tickMs = 4, int tailMs = 400)
    {
        var output = new List<TouchFrame>();
        long? now = null;
        foreach (var rp in packets)
        {
            if (now is { } n)
                for (long t = n + tickMs * 1000L; t < rp.TUs; t += tickMs * 1000L) output.AddRange(table.Tick(t));
            output.AddRange(table.Process(rp.ToPacket(), rp.TUs));
            now = rp.TUs;
        }
        if (now is { } end)
            for (long t = end + tickMs * 1000L; t <= end + tailMs * 1000L; t += tickMs * 1000L) output.AddRange(table.Tick(t));
        return output;
    }
}
