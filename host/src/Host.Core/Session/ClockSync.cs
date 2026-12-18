namespace TVTouch.Host.Core.Session;

/// <summary>Một mẫu ping/pong.</summary>
public readonly record struct ClockSample(long T1, long T2, long T3, long T4)
{
    /// <summary><c>offset(B−A) = ((t2−t1)+(t3−t4))/2</c>.</summary>
    public double OffsetUs => ((T2 - T1) + (double)(T3 - T4)) / 2.0;
    /// <summary><c>rtt = (t4−t1)−(t3−t2)</c>.</summary>
    public long RttUs => (T4 - T1) - (T3 - T2);
}

/// <summary>
/// Đồng bộ đồng hồ (protocol.md §4, spec 5.4): A (Host) gửi ping{t1}; B (Sensor) trả pong{t1,t2,t3}; A ghi t4.
/// Lấy offset của mẫu có rtt nhỏ nhất trong 8 mẫu gần nhất. Offset là offset(S−H). An toàn đa luồng.
/// </summary>
public sealed class ClockSync
{
    /// <summary>Số mẫu giữ lại.</summary>
    public const int Window = 8;
    private readonly Queue<ClockSample> _samples = new();
    private readonly object _lock = new();

    /// <summary>Thêm mẫu (bỏ mẫu rtt âm — dữ liệu hỏng).</summary>
    public void Add(long t1, long t2, long t3, long t4)
    {
        var s = new ClockSample(t1, t2, t3, t4);
        if (s.RttUs < 0) return;
        lock (_lock)
        {
            _samples.Enqueue(s);
            while (_samples.Count > Window) _samples.Dequeue();
        }
    }

    /// <summary>Số mẫu.</summary>
    public int Count { get { lock (_lock) return _samples.Count; } }

    /// <summary>Mẫu tốt nhất (rtt nhỏ nhất) hoặc null.</summary>
    public ClockSample? Best
    {
        get
        {
            lock (_lock)
            {
                if (_samples.Count == 0) return null;
                return _samples.MinBy(s => s.RttUs);
            }
        }
    }

    /// <summary>offset(S−H) µs, null nếu chưa có mẫu.</summary>
    public double? OffsetUs => Best?.OffsetUs;
    /// <summary>rtt nhỏ nhất (µs).</summary>
    public long? BestRttUs => Best?.RttUs;
}
