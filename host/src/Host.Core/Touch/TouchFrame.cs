namespace TVTouch.Host.Core.Touch;

/// <summary>Pha sự kiện chạm đầu ra của <see cref="TouchTable"/>.</summary>
public enum TouchPhase
{
    /// <summary>Chạm xuống.</summary>
    Down,
    /// <summary>Cập nhật (di chuyển hoặc giữ yên).</summary>
    Update,
    /// <summary>Nhấc lên (luôn tại vị trí cuối đã gửi).</summary>
    Up,
    /// <summary>Lơ lửng (không chạm).</summary>
    Hover,
}

/// <summary>
/// Một sự kiện chạm đã chuẩn hoá cho Host. Toạ độ <see cref="Px"/>/<see cref="Py"/> là pixel vật lý trên desktop ảo.
/// </summary>
public readonly record struct TouchFrame(
    byte Id,
    TouchPhase Phase,
    ushort X16,
    ushort Y16,
    double Px,
    double Py,
    double SizePx,
    double SizeMm,
    byte Confidence,
    byte HoverMm,
    ulong CaptureTimeUs,
    bool Synthetic = false,
    bool Canceled = false)
{
    /// <inheritdoc />
    public override string ToString() => $"{Id}:{Phase}@({Px:0.#},{Py:0.#}){(Synthetic ? "*" : "")}{(Canceled ? "!" : "")}";
}
