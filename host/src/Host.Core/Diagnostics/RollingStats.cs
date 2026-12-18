namespace TVTouch.Host.Core.Diagnostics;

/// <summary>
/// Thống kê độ trễ cuộn (N mẫu gần nhất): p50, p95, trung bình và histogram 10 ms. An toàn đa luồng.
/// </summary>
public sealed class LatencyStats
{
    /// <summary>Độ rộng một ô histogram (ms).</summary>
    public const int BinMs = 10;
    /// <summary>Số ô (ô cuối gom ≥ 200 ms).</summary>
    public const int BinCount = 21;

    private readonly double[] _samples;
    private int _count, _next;
    private readonly object _lock = new();

    /// <summary>Tạo với dung lượng <paramref name="capacity"/> mẫu.</summary>
    public LatencyStats(int capacity = 1000) => _samples = new double[capacity];

    /// <summary>Số mẫu hiện có.</summary>
    public int Count { get { lock (_lock) return _count; } }

    /// <summary>Thêm mẫu (ms). Bỏ giá trị âm/NaN/vô lý (&gt; 10 s, do đồng hồ chưa đồng bộ).</summary>
    public void Add(double ms)
    {
        if (double.IsNaN(ms) || ms < 0 || ms > 10_000) return;
        lock (_lock)
        {
            _samples[_next] = ms;
            _next = (_next + 1) % _samples.Length;
            if (_count < _samples.Length) _count++;
        }
    }

    /// <summary>Xoá.</summary>
    public void Reset() { lock (_lock) { _count = 0; _next = 0; } }

    /// <summary>Ảnh chụp số liệu.</summary>
    public LatencySnapshot Snapshot()
    {
        double[] copy;
        lock (_lock) copy = _samples.Take(_count).ToArray();
        var bins = new int[BinCount];
        foreach (var s in copy) bins[Math.Min(BinCount - 1, (int)(s / BinMs))]++;
        if (copy.Length == 0) return new LatencySnapshot(0, double.NaN, double.NaN, double.NaN, bins);
        Array.Sort(copy);
        return new LatencySnapshot(copy.Length, Percentile(copy, 0.50), Percentile(copy, 0.95), copy.Average(), bins);
    }

    /// <summary>Phân vị theo nội suy tuyến tính trên mảng đã sắp xếp.</summary>
    public static double Percentile(IReadOnlyList<double> sorted, double p)
    {
        if (sorted.Count == 0) return double.NaN;
        double rank = p * (sorted.Count - 1);
        int lo = (int)Math.Floor(rank), hi = (int)Math.Ceiling(rank);
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (rank - lo);
    }
}

/// <summary>Số liệu độ trễ.</summary>
public sealed record LatencySnapshot(int Count, double P50Ms, double P95Ms, double MeanMs, int[] Histogram);

/// <summary>Đếm tần số sự kiện trong cửa sổ trượt 1 s (fps gói). An toàn đa luồng.</summary>
public sealed class RateCounter
{
    private readonly Queue<long> _times = new();
    private readonly long _windowUs;
    private readonly object _lock = new();

    /// <summary>Tạo với cửa sổ <paramref name="windowMs"/>.</summary>
    public RateCounter(int windowMs = 1000) => _windowUs = windowMs * 1000L;

    /// <summary>Ghi một sự kiện.</summary>
    public void Mark(long nowUs)
    {
        lock (_lock)
        {
            _times.Enqueue(nowUs);
            Trim(nowUs);
        }
    }

    /// <summary>Tần số (Hz).</summary>
    public double Rate(long nowUs)
    {
        lock (_lock)
        {
            Trim(nowUs);
            return _times.Count * 1_000_000.0 / _windowUs;
        }
    }

    private void Trim(long now)
    {
        while (_times.Count > 0 && now - _times.Peek() > _windowUs) _times.Dequeue();
    }
}
