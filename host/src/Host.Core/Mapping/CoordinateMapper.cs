namespace TVTouch.Host.Core.Mapping;

/// <summary>
/// Đổi toạ độ chuẩn hoá u16 → pixel vật lý trên desktop ảo (spec 6.3):
/// <c>px = bounds.X + u16 / 65535 × bounds.Width</c>. Kèm quy đổi mm ↔ px để tính vùng tiếp xúc và ngưỡng cử chỉ.
/// </summary>
public sealed class CoordinateMapper
{
    /// <summary>Đường kính tiếp xúc mặc định khi Sensor không biết (mm).</summary>
    public const double DefaultContactMm = 8.0;

    /// <summary>Tạo mapper cho màn <paramref name="display"/>.</summary>
    /// <param name="display">Màn đích.</param>
    /// <param name="diagonalInch">Cỡ inch người dùng nhập (ưu tiên hơn EDID khi có).</param>
    public CoordinateMapper(DisplayInfo display, double? diagonalInch = null)
    {
        Display = display;
        (MmPerPxX, MmPerPxY, PhysicalSizeSource) = ComputeMmPerPx(display, diagonalInch);
    }

    /// <summary>Màn đích.</summary>
    public DisplayInfo Display { get; }
    /// <summary>mm mỗi px theo X.</summary>
    public double MmPerPxX { get; }
    /// <summary>mm mỗi px theo Y.</summary>
    public double MmPerPxY { get; }
    /// <summary>Nguồn kích thước: <c>inch|edid|fallback96dpi</c>.</summary>
    public string PhysicalSizeSource { get; }
    /// <summary>mm mỗi px trung bình.</summary>
    public double MmPerPx => (MmPerPxX + MmPerPxY) / 2;
    /// <summary>Chiều rộng vật lý (mm).</summary>
    public double WidthMm => MmPerPxX * Display.WidthPx;
    /// <summary>Chiều cao vật lý (mm).</summary>
    public double HeightMm => MmPerPxY * Display.HeightPx;

    /// <summary>Ánh xạ u16 → px (double, desktop ảo).</summary>
    public (double X, double Y) Map(ushort x, ushort y) => Map(Display.X, Display.Y, Display.WidthPx, Display.HeightPx, x, y);

    /// <summary>Công thức spec 6.3.</summary>
    public static (double X, double Y) Map(double bx, double by, double bw, double bh, ushort x, ushort y)
        => (bx + x / 65535.0 * bw, by + y / 65535.0 * bh);

    /// <summary>Đường kính vùng tiếp xúc (px) từ sizeMm10; 0 ⇒ mặc định 8 mm.</summary>
    public double ContactDiameterPx(ushort sizeMm10)
    {
        double mm = sizeMm10 == 0 ? DefaultContactMm : sizeMm10 / 10.0;
        return Math.Max(2.0, mm / MmPerPx);
    }

    /// <summary>mm → px.</summary>
    public double MmToPx(double mm) => mm / MmPerPx;
    /// <summary>px → mm.</summary>
    public double PxToMm(double px) => px * MmPerPx;

    /// <summary>Tính mm/px: ưu tiên inch người dùng, rồi EDID, rồi 96 dpi × scale.</summary>
    public static (double X, double Y, string Source) ComputeMmPerPx(DisplayInfo d, double? diagonalInch)
    {
        if (d.WidthPx <= 0 || d.HeightPx <= 0) return (25.4 / 96, 25.4 / 96, "fallback96dpi");
        if (diagonalInch is > 0)
        {
            double diagPx = Math.Sqrt((double)d.WidthPx * d.WidthPx + (double)d.HeightPx * d.HeightPx);
            double mmPerPx = diagonalInch.Value * 25.4 / diagPx; // giả định điểm ảnh vuông
            return (mmPerPx, mmPerPx, "inch");
        }
        if (d.WidthMm > 0 && d.HeightMm > 0)
            return (d.WidthMm / d.WidthPx, d.HeightMm / d.HeightPx, "edid");
        double scale = d.Scale > 0 ? d.Scale : 1.0;
        double f = 25.4 / (96.0 * scale);
        return (f, f, "fallback96dpi");
    }
}
