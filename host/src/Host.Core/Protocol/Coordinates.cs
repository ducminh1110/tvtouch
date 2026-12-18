namespace TVTouch.Host.Core.Protocol;

/// <summary>Toạ độ chuẩn hoá u16 (protocol.md §5).</summary>
public static class Coordinates
{
    /// <summary><c>u16 = round(clamp(v, 0, 1) × 65535)</c> (làm tròn nửa lên, như bản tham chiếu Python).</summary>
    public static ushort ToU16(double v)
    {
        if (double.IsNaN(v)) return 0;
        v = Math.Clamp(v, 0.0, 1.0);
        return (ushort)Math.Floor(v * 65535 + 0.5);
    }

    /// <summary><c>v = u16 / 65535</c>.</summary>
    public static double FromU16(ushort u) => u / 65535.0;
}
