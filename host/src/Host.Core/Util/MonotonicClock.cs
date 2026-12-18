using System.Diagnostics;

namespace TVTouch.Host.Core.Util;

/// <summary>Nguồn thời gian đơn điệu (µs). Cho phép thay bằng đồng hồ giả trong test.</summary>
public interface IClock
{
    /// <summary>Thời điểm hiện tại, micro-giây, đơn điệu.</summary>
    long NowUs { get; }
}

/// <summary>Đồng hồ thật dựa trên <see cref="Stopwatch"/> (đơn điệu, độ phân giải cao).</summary>
public sealed class SystemClock : IClock
{
    /// <summary>Thể hiện dùng chung.</summary>
    public static readonly SystemClock Instance = new();
    private static readonly double TicksToUs = 1_000_000.0 / Stopwatch.Frequency;

    /// <inheritdoc />
    public long NowUs => (long)(Stopwatch.GetTimestamp() * TicksToUs);
}

/// <summary>Đồng hồ điều khiển bằng tay cho test tất định.</summary>
public sealed class ManualClock : IClock
{
    private long _now;

    /// <summary>Tạo đồng hồ bắt đầu ở <paramref name="startUs"/>.</summary>
    public ManualClock(long startUs = 1_000_000) => _now = startUs;

    /// <inheritdoc />
    public long NowUs => Interlocked.Read(ref _now);

    /// <summary>Tiến đồng hồ thêm <paramref name="us"/> micro-giây.</summary>
    public void AdvanceUs(long us) => Interlocked.Add(ref _now, us);

    /// <summary>Tiến đồng hồ thêm <paramref name="ms"/> mili-giây.</summary>
    public void AdvanceMs(double ms) => AdvanceUs((long)(ms * 1000));

    /// <summary>Đặt thời điểm tuyệt đối.</summary>
    public void SetUs(long us) => Interlocked.Exchange(ref _now, us);
}
