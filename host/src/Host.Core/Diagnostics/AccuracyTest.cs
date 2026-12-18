namespace TVTouch.Host.Core.Diagnostics;

/// <summary>Một mục tiêu (toạ độ chuẩn hoá) và các lần chạm đã ghi (px).</summary>
public sealed class AccuracyTarget
{
    /// <summary>Hàng (0..4).</summary>
    public int Row { get; init; }
    /// <summary>Cột (0..4).</summary>
    public int Col { get; init; }
    /// <summary>X chuẩn hoá.</summary>
    public double Nx { get; init; }
    /// <summary>Y chuẩn hoá.</summary>
    public double Ny { get; init; }
    /// <summary>Sai số từng lần chạm (mm).</summary>
    public List<double> ErrorsMm { get; } = new();
}

/// <summary>Kết quả bài kiểm tra.</summary>
public sealed record AccuracyResult(int Taps, double MeanMm, double P95Mm, double MaxMm, double[,] HeatmapMm);

/// <summary>
/// Bài kiểm tra độ chính xác (spec 9.2.1): lưới 5×5 mục tiêu, mỗi mục chạm 3 lần, thứ tự ngẫu nhiên;
/// ra sai số trung bình, p95 (mm) và bản đồ nhiệt theo vùng.
/// </summary>
public sealed class AccuracyTest
{
    /// <summary>Số hàng/cột.</summary>
    public const int Grid = 5;
    /// <summary>Số lần chạm mỗi mục tiêu.</summary>
    public const int TapsPerTarget = 3;
    /// <summary>Lề lưới (tỉ lệ màn).</summary>
    public const double Margin = 0.1;

    private readonly List<AccuracyTarget> _targets = new();
    private readonly List<int> _order;
    private int _index;

    /// <summary>Tạo bài kiểm tra; <paramref name="seed"/> cố định thứ tự (test).</summary>
    public AccuracyTest(int? seed = null)
    {
        for (int r = 0; r < Grid; r++)
            for (int c = 0; c < Grid; c++)
                _targets.Add(new AccuracyTarget
                {
                    Row = r, Col = c,
                    Nx = Margin + c * (1 - 2 * Margin) / (Grid - 1),
                    Ny = Margin + r * (1 - 2 * Margin) / (Grid - 1),
                });
        var rnd = seed is { } s ? new Random(s) : new Random();
        _order = Enumerable.Range(0, _targets.Count).SelectMany(i => Enumerable.Repeat(i, TapsPerTarget))
            .OrderBy(_ => rnd.Next()).ToList();
    }

    /// <summary>Tất cả mục tiêu.</summary>
    public IReadOnlyList<AccuracyTarget> Targets => _targets;
    /// <summary>Tổng số lần chạm cần.</summary>
    public int TotalTaps => _order.Count;
    /// <summary>Số lần đã chạm.</summary>
    public int Completed => _index;
    /// <summary>Đã xong.</summary>
    public bool IsComplete => _index >= _order.Count;
    /// <summary>Mục tiêu hiện tại (null khi xong).</summary>
    public AccuracyTarget? Current => IsComplete ? null : _targets[_order[_index]];

    /// <summary>Ghi một lần chạm tại (px, py) tương đối gốc màn; <paramref name="mmPerPx"/> của màn.</summary>
    public void RecordTap(double px, double py, int widthPx, int heightPx, double mmPerPx)
    {
        var t = Current;
        if (t is null) return;
        double dx = px - t.Nx * widthPx, dy = py - t.Ny * heightPx;
        t.ErrorsMm.Add(Math.Sqrt(dx * dx + dy * dy) * mmPerPx);
        _index++;
    }

    /// <summary>Tính kết quả từ các lần chạm đã ghi.</summary>
    public AccuracyResult Result()
    {
        var all = _targets.SelectMany(t => t.ErrorsMm).OrderBy(e => e).ToArray();
        var heat = new double[Grid, Grid];
        foreach (var t in _targets) heat[t.Row, t.Col] = t.ErrorsMm.Count == 0 ? double.NaN : t.ErrorsMm.Average();
        if (all.Length == 0) return new AccuracyResult(0, double.NaN, double.NaN, double.NaN, heat);
        return new AccuracyResult(all.Length, all.Average(), LatencyStats.Percentile(all, 0.95), all[^1], heat);
    }
}
