using Avalonia.Media.Imaging;
using QRCoder;

namespace TVTouch.Host.Overlay;

/// <summary>Mã QR qua QRCoder.</summary>
public static class QrModules
{
    /// <summary>Ma trận module KHÔNG gồm quiet zone (QRCoder thêm sẵn 4 module mỗi phía — bỏ đi).</summary>
    public static bool[,] Matrix(string text, QRCodeGenerator.ECCLevel ecc = QRCodeGenerator.ECCLevel.M)
    {
        using var gen = new QRCodeGenerator();
        using var data = gen.CreateQrCode(text, ecc);
        var rows = data.ModuleMatrix;
        int q = Core.Protocol.CalibrationQr.QuietZoneModules;
        int n = rows.Count - 2 * q;
        var m = new bool[n, n];
        for (int y = 0; y < n; y++)
            for (int x = 0; x < n; x++)
                m[y, x] = rows[y + q][x + q];
        return m;
    }

    /// <summary>Ảnh PNG của mã QR (trang Home: URI ghép đôi).</summary>
    public static Bitmap CreateBitmap(string text, int pixelsPerModule = 8)
    {
        using var gen = new QRCodeGenerator();
        using var data = gen.CreateQrCode(text, QRCodeGenerator.ECCLevel.M);
        var png = new PngByteQRCode(data).GetGraphic(pixelsPerModule);
        using var ms = new MemoryStream(png);
        return new Bitmap(ms);
    }
}
