using System.Diagnostics;
using System.IO.Compression;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using Serilog;
using TVTouch.Host.App.Localization;
using TVTouch.Host.App.Runtime;
using TVTouch.Host.Core.Diagnostics;
using TVTouch.Host.Core.Settings;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.App.UI;

/// <summary>Chẩn đoán: số liệu trực tiếp, bài kiểm tra độ chính xác 5×5 + bản đồ nhiệt, ghi phiên, xuất log (spec 6.7.5).</summary>
internal sealed class DiagnosticsPage : UserControl
{
    private readonly HostRuntime _rt;
    private readonly TextBlock _latency = Ui.Text("");
    private readonly TextBlock _rates = Ui.Text("");
    private readonly TextBlock _sensor = Ui.Text("");
    private readonly TextBlock _clock = Ui.Text("");
    private readonly TextBlock _histogram = new() { FontFamily = new FontFamily("monospace"), FontSize = 11 };
    private readonly TextBlock _accuracy = Ui.Text("");
    private readonly UniformGrid _heat = new() { Rows = AccuracyTest.Grid, Columns = AccuracyTest.Grid, Width = 250, Height = 150, HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Left };
    private readonly TextBlock _msg = Ui.Text("", 12);
    private readonly Button _record;

    public DiagnosticsPage(HostRuntime rt)
    {
        _rt = rt;
        _record = Ui.Btn(L.Record, ToggleRecord);
        Content = Ui.Scroll(Ui.Column(
            Ui.Header(L.TabDiagnostics),
            _latency, _rates, _sensor, _clock, _histogram,
            new Separator(),
            Ui.Btn(L.AccuracyStart, StartAccuracy), _accuracy, _heat,
            new Separator(),
            Ui.Row(Ui.Btn(L.ExportLogs, () => _ = ExportLogsAsync()), Ui.Btn(L.OpenLogs, OpenLogs), _record),
            _msg));
        rt.Overlay.AccuracyCompleted += r => Dispatcher.UIThread.Post(() => ShowAccuracy(r));
        new DispatcherTimer(TimeSpan.FromMilliseconds(500), DispatcherPriority.Background, (_, _) => Tick()).Start();
    }

    private void Tick()
    {
        if (!IsEffectivelyVisible) return;
        var l = _rt.Pipeline.Latency.Snapshot();
        _latency.Text = L.F("DiagLatency", l.P50Ms, l.P95Ms, l.Count);
        var session = _rt.Server?.RunningSessions.FirstOrDefault();
        var c = session?.Counters;
        _rates.Text = L.F("DiagRates", _rt.Pipeline.PacketRate.Rate(SystemClock.Instance.NowUs), c?.LossRate ?? 0,
            _rt.Server?.Udp.Counters.AuthFailures ?? 0, _rt.Pipeline.InjectErrors);
        if (session?.LastStats is { } st) _sensor.Text = L.F("DiagSensor", st.Fps, st.ProcMs, st.Thermal, st.Battery);
        if (session?.Clock.Best is { } best) _clock.Text = L.F("DiagClock", best.OffsetUs / 1000.0, best.RttUs / 1000.0);
        int max = Math.Max(1, l.Histogram.Max());
        _histogram.Text = string.Join("\n", l.Histogram.Select((n, i) =>
            $"{(i == l.Histogram.Length - 1 ? $">{i * LatencyStats.BinMs}" : $"{i * LatencyStats.BinMs}-{(i + 1) * LatencyStats.BinMs}"),8} ms │{new string('█', n * 40 / max)} {n}"));
    }

    private void StartAccuracy()
    {
        _rt.Overlay.StartAccuracyTest(new AccuracyTest());
        _accuracy.Text = "…";
    }

    private void ShowAccuracy(AccuracyResult r)
    {
        _accuracy.Text = L.F("AccuracyResult", r.MeanMm, r.P95Mm, r.MaxMm);
        _heat.Children.Clear();
        for (int row = 0; row < AccuracyTest.Grid; row++)
            for (int col = 0; col < AccuracyTest.Grid; col++)
            {
                double e = r.HeatmapMm[row, col];
                double k = double.IsNaN(e) ? 0 : Math.Clamp(e / 15.0, 0, 1); // 0 mm xanh → ≥15 mm đỏ
                var color = Color.FromRgb((byte)(255 * k), (byte)(200 * (1 - k)), 60);
                _heat.Children.Add(new Border
                {
                    Background = new SolidColorBrush(color), Margin = new Thickness(1),
                    Child = new TextBlock { Text = double.IsNaN(e) ? "–" : e.ToString("0.0"), FontSize = 11, Foreground = Brushes.White,
                        HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Center, VerticalAlignment = Avalonia.Layout.VerticalAlignment.Center },
                });
            }
    }

    private void ToggleRecord()
    {
        var path = _rt.ToggleRecording();
        _record.Content = path is null ? L.Record : L.StopRecord;
        _msg.Text = path ?? "";
    }

    private async Task ExportLogsAsync()
    {
        try
        {
            var top = TopLevel.GetTopLevel(this);
            if (top is null) return;
            var file = await top.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
            {
                SuggestedFileName = $"tvtouch-logs-{DateTime.Now:yyyyMMdd-HHmmss}.zip",
                DefaultExtension = "zip",
            });
            if (file is null) return;
            var tmp = Path.Combine(Path.GetTempPath(), $"tvtouch-logs-{Guid.NewGuid():N}.zip");
            using (var zip = ZipFile.Open(tmp, ZipArchiveMode.Create))
            {
                foreach (var f in Directory.EnumerateFiles(ConfigPaths.LogDir))
                {
                    // tệp log đang mở chia sẻ: sao chép qua luồng đọc cho phép ghi
                    using var src = new FileStream(f, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
                    using var dst = zip.CreateEntry(Path.GetFileName(f)).Open();
                    await src.CopyToAsync(dst);
                }
                // settings.json không chứa bí mật (bí mật ghép đôi nằm trong devices.json — KHÔNG xuất).
                if (File.Exists(ConfigPaths.SettingsFile)) zip.CreateEntryFromFile(ConfigPaths.SettingsFile, "settings.json");
            }
            await using (var outStream = await file.OpenWriteAsync())
            await using (var inStream = File.OpenRead(tmp))
                await inStream.CopyToAsync(outStream);
            File.Delete(tmp);
            _msg.Text = L.F("Exported", file.Name);
        }
        catch (Exception ex)
        {
            Log.Error(ex, "Export logs failed");
            _msg.Text = ex.Message;
        }
    }

    private static void OpenLogs()
    {
        try
        {
            Directory.CreateDirectory(ConfigPaths.LogDir);
            var opener = OperatingSystem.IsWindows() ? "explorer.exe" : OperatingSystem.IsMacOS() ? "open" : "xdg-open";
            Process.Start(new ProcessStartInfo(opener, $"\"{ConfigPaths.LogDir}\"") { UseShellExecute = false });
        }
        catch (Exception ex) { Log.Warning(ex, "Cannot open log folder"); }
    }
}
