namespace TVTouch.Host.Core.Protocol;

/// <summary>Màu của một hình nguyên thuỷ trên mẫu hiệu chuẩn.</summary>
public enum PatternColor
{
    /// <summary>Đen.</summary>
    Black,
    /// <summary>Trắng.</summary>
    White,
}

/// <summary>Hình nguyên thuỷ (pixel vật lý, gốc = góc trên-trái màn).</summary>
public abstract record PatternPrimitive(PatternColor Color);

/// <summary>Hình chữ nhật đặc.</summary>
public sealed record PatternRect(double X, double Y, double W, double H, PatternColor Color) : PatternPrimitive(Color);

/// <summary>Hình tròn đặc.</summary>
public sealed record PatternCircle(double Cx, double Cy, double Diameter, PatternColor Color) : PatternPrimitive(Color);

/// <summary>Mã QR hiệu chuẩn (lớp phủ tự vẽ module bằng QRCoder).</summary>
public sealed record PatternQr(QrPlacement Placement) : PatternPrimitive(PatternColor.Black);

/// <summary>
/// Hình học các mẫu <c>calib_show</c> (protocol.md §4) theo pixel vật lý — thuần tuý, không phụ thuộc UI, kiểm thử được.
/// Nền luôn đen đục; lớp phủ vẽ theo thứ tự danh sách.
/// </summary>
public static class CalibrationPattern
{
    /// <summary>Tên mẫu hợp lệ.</summary>
    public static readonly IReadOnlySet<string> Names = new HashSet<string> { "black", "qr", "frame", "dots", "crosses", "target" };

    /// <summary>Dựng danh sách hình cho thông điệp.</summary>
    public static IReadOnlyList<PatternPrimitive> Build(CalibShowMessage m, int widthPx, int heightPx)
    {
        var list = new List<PatternPrimitive> { new PatternRect(0, 0, widthPx, heightPx, PatternColor.Black) };
        double dotD = (m.DotDiameter is > 0 and < 0.5 ? m.DotDiameter : 0.02) * widthPx;
        switch (m.Pattern)
        {
            case "qr":
                foreach (var q in CalibrationQr.Layout(widthPx, heightPx, m.Nonce, m.QrSize)) list.Add(new PatternQr(q));
                break;
            case "frame":
                list.AddRange(Checker(widthPx, heightPx));
                foreach (var q in CalibrationQr.Layout(widthPx, heightPx, m.Nonce, m.QrSize)) list.Add(new PatternQr(q));
                break;
            case "dots":
                if (m.On)
                    foreach (var p in m.Points)
                        list.Add(new PatternCircle(p.X * widthPx, p.Y * heightPx, dotD, PatternColor.White));
                break;
            case "crosses":
                foreach (var p in m.Points) list.AddRange(Cross(p.X * widthPx, p.Y * heightPx, Math.Max(dotD * 2, 24), Math.Max(2, Math.Round(heightPx / 540.0))));
                break;
            case "target":
                if (m.Points.Count > 0) list.AddRange(Target(m.Points[0].X * widthPx, m.Points[0].Y * heightPx, Math.Max(dotD * 2.5, 40)));
                break;
        }
        return list;
    }

    /// <summary>Viền caro dày <c>0.02 × H</c> quanh mép màn (ô vuông cạnh = độ dày).</summary>
    public static IEnumerable<PatternRect> Checker(int w, int h)
    {
        double t = CalibrationQr.CheckerBorderThickness(h);
        if (t < 1) yield break;
        int nx = Math.Max(1, (int)Math.Round(w / t)), ny = Math.Max(1, (int)Math.Round(h / t));
        double cw = (double)w / nx, ch = (double)h / ny;
        for (int i = 0; i < nx; i++)
        {
            var c = i % 2 == 0 ? PatternColor.White : PatternColor.Black;
            yield return new PatternRect(i * cw, 0, cw, t, c);
            yield return new PatternRect(i * cw, h - t, cw, t, (nx + i) % 2 == 0 ? PatternColor.White : PatternColor.Black);
        }
        for (int j = 1; j < ny - 1; j++)
        {
            var c = j % 2 == 0 ? PatternColor.White : PatternColor.Black;
            yield return new PatternRect(0, j * ch, t, ch, c);
            yield return new PatternRect(w - t, j * ch, t, ch, c);
        }
    }

    /// <summary>Dấu cộng trắng tâm (cx, cy).</summary>
    public static IEnumerable<PatternRect> Cross(double cx, double cy, double size, double thickness)
    {
        yield return new PatternRect(cx - size / 2, cy - thickness / 2, size, thickness, PatternColor.White);
        yield return new PatternRect(cx - thickness / 2, cy - size / 2, thickness, size, PatternColor.White);
    }

    /// <summary>Mục tiêu: các vòng trắng/đen đồng tâm + tâm trắng.</summary>
    public static IEnumerable<PatternPrimitive> Target(double cx, double cy, double diameter)
    {
        yield return new PatternCircle(cx, cy, diameter, PatternColor.White);
        yield return new PatternCircle(cx, cy, diameter * 0.75, PatternColor.Black);
        yield return new PatternCircle(cx, cy, diameter * 0.5, PatternColor.White);
        yield return new PatternCircle(cx, cy, diameter * 0.25, PatternColor.Black);
        yield return new PatternCircle(cx, cy, Math.Max(3, diameter * 0.08), PatternColor.White);
    }
}
