using System.Globalization;

namespace TVTouch.Host.Core.Protocol;

/// <summary>Góc QR hiệu chuẩn.</summary>
public enum QrCorner
{
    /// <summary>Trên-trái.</summary>
    TL,
    /// <summary>Trên-phải.</summary>
    TR,
    /// <summary>Dưới-phải.</summary>
    BR,
    /// <summary>Dưới-trái.</summary>
    BL,
}

/// <summary>Vị trí một mã QR trên màn (pixel vật lý, tương đối với gốc màn).</summary>
public readonly record struct QrPlacement(QrCorner Corner, double X, double Y, double Side, string Payload);

/// <summary>
/// Nội dung và bố cục mã QR hiệu chuẩn (protocol.md §4, quyết định P13):
/// payload <c>TVT1:&lt;corner&gt;:&lt;W&gt;x&lt;H&gt;:&lt;nonce&gt;</c>; cạnh <c>s = qrSize × H</c>; lề <c>m = 0.02 × H</c>.
/// <c>s</c> là cạnh của ký hiệu QR không kể quiet zone; quiet zone 4 module vẽ bao quanh.
/// </summary>
public static class CalibrationQr
{
    /// <summary>Tỉ lệ lề theo chiều cao.</summary>
    public const double MarginFraction = 0.02;
    /// <summary>qrSize mặc định.</summary>
    public const double DefaultQrSize = 0.12;
    /// <summary>Số module quiet zone.</summary>
    public const int QuietZoneModules = 4;

    /// <summary>Dựng payload.</summary>
    public static string Payload(QrCorner corner, int widthPx, int heightPx, string nonce)
        => string.Create(CultureInfo.InvariantCulture, $"TVT1:{corner}:{widthPx}x{heightPx}:{nonce}");

    /// <summary>Tính 4 vị trí QR.</summary>
    public static IReadOnlyList<QrPlacement> Layout(int widthPx, int heightPx, string nonce, double qrSize = DefaultQrSize)
    {
        if (qrSize <= 0 || qrSize > 0.5) qrSize = DefaultQrSize;
        double s = qrSize * heightPx;
        double m = MarginFraction * heightPx;
        double right = widthPx - m - s, bottom = heightPx - m - s;
        return
        [
            new(QrCorner.TL, m, m, s, Payload(QrCorner.TL, widthPx, heightPx, nonce)),
            new(QrCorner.TR, right, m, s, Payload(QrCorner.TR, widthPx, heightPx, nonce)),
            new(QrCorner.BR, right, bottom, s, Payload(QrCorner.BR, widthPx, heightPx, nonce)),
            new(QrCorner.BL, m, bottom, s, Payload(QrCorner.BL, widthPx, heightPx, nonce)),
        ];
    }

    /// <summary>Độ dày viền caro (mẫu <c>frame</c>): 2% chiều cao.</summary>
    public static double CheckerBorderThickness(int heightPx) => MarginFraction * heightPx;
}
