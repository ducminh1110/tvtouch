using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using TVTouch.Host.Core.Protocol;

namespace TVTouch.Host.Overlay;

/// <summary>
/// Bề mặt vẽ của lớp phủ. Mọi toạ độ mô hình là PIXEL VẬT LÝ; khi vẽ chia cho <c>RenderScaling</c> (DIP = px / scale)
/// và làm tròn mép theo px để mẫu hiệu chuẩn khớp pixel (spec 6.5: "không qua co giãn DPI").
/// </summary>
internal sealed class OverlaySurface : Control
{
    private static readonly IBrush Black = Brushes.Black, White = Brushes.White;
    private static readonly IBrush RingFill = new SolidColorBrush(Color.FromArgb(70, 0, 170, 255));
    private static readonly IPen RingPen = new Pen(new SolidColorBrush(Color.FromArgb(220, 0, 170, 255)), 3);
    private static readonly IPen StrokePen = new Pen(new SolidColorBrush(Color.FromArgb(230, 255, 60, 60)), 6, lineCap: PenLineCap.Round, lineJoin: PenLineJoin.Round);
    private static readonly IBrush ToastBg = new SolidColorBrush(Color.FromArgb(220, 30, 30, 30));
    private static readonly IBrush TileBg = new SolidColorBrush(Color.FromArgb(235, 40, 44, 52));
    private static readonly IBrush Dim = new SolidColorBrush(Color.FromArgb(160, 0, 0, 0));

    private readonly OverlayModel _model;
    private readonly Func<long> _nowUs;

    public OverlaySurface(OverlayModel model, Func<long> nowUs)
    {
        _model = model;
        _nowUs = nowUs;
        RenderOptions.SetEdgeMode(this, EdgeMode.Aliased);
        IsHitTestVisible = false;
    }

    private double Scale => (TopLevel.GetTopLevel(this)?.RenderScaling) is { } s && s > 0 ? s : 1;

    private Rect PxRect(double x, double y, double w, double h)
    {
        double s = Scale;
        double l = Math.Round(x), t = Math.Round(y), r = Math.Round(x + w), b = Math.Round(y + h);
        return new Rect(l / s, t / s, Math.Max(0, r - l) / s, Math.Max(0, b - t) / s);
    }

    public override void Render(DrawingContext ctx)
    {
        var m = _model;
        double s = Scale;
        long now = _nowUs();

        if (m.Calibration is { } prims)
        {
            foreach (var p in prims) DrawPrimitive(ctx, p);
            return; // khi hiệu chuẩn chỉ vẽ mẫu
        }

        if (m.Strokes.Count > 0)
        {
            foreach (var stroke in m.Strokes)
                for (int i = 1; i < stroke.Count; i++)
                    ctx.DrawLine(StrokePen, new Point(stroke[i - 1].X / s, stroke[i - 1].Y / s), new Point(stroke[i].X / s, stroke[i].Y / s));
        }

        if (m.Launcher is { } tiles)
        {
            ctx.FillRectangle(Dim, new Rect(0, 0, m.WidthPx / s, m.HeightPx / s));
            foreach (var t in tiles)
            {
                ctx.FillRectangle(TileBg, PxRect(t.X, t.Y, t.W, t.H), (float)(12 / s));
                DrawCenteredText(ctx, t.Item.Title, (t.X + t.W / 2) / s, (t.Y + t.H / 2) / s, Math.Max(14, t.H * 0.12) / s, White);
            }
        }

        if (m.AccuracyTarget is { } at)
        {
            ctx.FillRectangle(Dim, new Rect(0, 0, m.WidthPx / s, m.HeightPx / s));
            foreach (var p in CalibrationPattern.Target(at.X, at.Y, Math.Max(40, m.HeightPx * 0.04))) DrawPrimitive(ctx, p);
            if (m.AccuracyText is { } txt) DrawCenteredText(ctx, txt, m.WidthPx / 2.0 / s, m.HeightPx * 0.08 / s, m.HeightPx * 0.025 / s, White);
        }

        if (m.ShowRings)
        {
            foreach (var r in m.Rings.Values)
            {
                double radius = Math.Max(18, r.SizePx * 1.2);
                double alpha = 1;
                if (r.UpUs is { } up) alpha = Math.Clamp(1 - (now - up) / 250_000.0, 0, 1);
                using (ctx.PushOpacity(alpha))
                    ctx.DrawEllipse(RingFill, RingPen, new Point(r.X / s, r.Y / s), radius / s, radius / s);
                double age = (now - r.DownUs) / 1000.0;
                if (age < 400) // gợn sóng khi chạm xuống
                {
                    double k = age / 400.0;
                    using (ctx.PushOpacity(1 - k))
                        ctx.DrawEllipse(null, RingPen, new Point(r.X / s, r.Y / s), (radius + 60 * k) / s, (radius + 60 * k) / s);
                }
            }
        }

        if (m.KeyboardButton is { } kb)
        {
            ctx.DrawEllipse(ToastBg, new Pen(White, 2), new Point(kb.X / s, kb.Y / s), kb.R / s, kb.R / s);
            DrawCenteredText(ctx, "⌨", kb.X / s, kb.Y / s, kb.R * 0.9 / s, White);
        }

        double ty = m.HeightPx * 0.85;
        foreach (var toast in m.Toasts)
        {
            double fs = Math.Max(16, m.HeightPx * 0.028) / s;
            var ft = Text(toast.Text, fs, White);
            double w = ft.Width + 40 / s, h = ft.Height + 24 / s, x = m.WidthPx / 2.0 / s - w / 2, y = ty / s - h / 2;
            ctx.FillRectangle(ToastBg, new Rect(x, y, w, h), (float)(h / 2));
            ctx.DrawText(ft, new Point(x + 20 / s, y + 12 / s));
            ty -= (h + 10 / s) * s;
        }
    }

    private void DrawPrimitive(DrawingContext ctx, PatternPrimitive p)
    {
        double s = Scale;
        switch (p)
        {
            case PatternRect r:
                ctx.FillRectangle(r.Color == PatternColor.White ? White : Black, PxRect(r.X, r.Y, r.W, r.H));
                break;
            case PatternCircle c:
                ctx.DrawEllipse(c.Color == PatternColor.White ? White : Black, null, new Point(c.Cx / s, c.Cy / s), c.Diameter / 2 / s, c.Diameter / 2 / s);
                break;
            case PatternQr q:
                DrawQr(ctx, q.Placement);
                break;
        }
    }

    private void DrawQr(DrawingContext ctx, QrPlacement q)
    {
        if (!_model.QrCache.TryGetValue(q.Payload, out var matrix))
            _model.QrCache[q.Payload] = matrix = QrModules.Matrix(q.Payload);
        int n = matrix.GetLength(0);
        double module = q.Side / n;
        double quiet = CalibrationQr.QuietZoneModules * module;
        ctx.FillRectangle(White, PxRect(q.X - quiet, q.Y - quiet, q.Side + 2 * quiet, q.Side + 2 * quiet));
        for (int y = 0; y < n; y++)
        {
            for (int x = 0; x < n; x++)
            {
                if (!matrix[y, x]) continue;
                // Mép module làm tròn theo px tuyệt đối ⇒ không khe hở, góc ngoài khớp (X, Y) và (X+s, Y+s).
                double l = Math.Round(q.X + x * module), t = Math.Round(q.Y + y * module);
                double r = Math.Round(q.X + (x + 1) * module), b = Math.Round(q.Y + (y + 1) * module);
                ctx.FillRectangle(Black, PxRect(l, t, r - l, b - t));
            }
        }
    }

    private static FormattedText Text(string text, double size, IBrush brush)
        => new(text, CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, Typeface.Default, Math.Max(1, size), brush);

    private static void DrawCenteredText(DrawingContext ctx, string text, double cx, double cy, double size, IBrush brush)
    {
        var ft = Text(text, size, brush);
        ctx.DrawText(ft, new Point(cx - ft.Width / 2, cy - ft.Height / 2));
    }
}
