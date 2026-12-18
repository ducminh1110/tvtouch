using System.Text.Json;
using System.Text.Json.Nodes;

namespace TVTouch.Host.Core.Settings;

/// <summary>
/// Mọi tham số chạm (quy tắc 10.3.4). Giá trị mặc định PHẢI khớp
/// <c>protocol/test-vectors/touch_config_defaults.json</c> (có test). JSON camelCase.
/// Host chỉ dùng một phần (hostReleaseTimeoutMs, hostReupdateMs, hoverMovesCursor, mac*, dwell*, touchSlopMm);
/// phần còn lại giữ để đồng bộ hai chiều qua tin <c>config</c>.
/// </summary>
public sealed class TouchConfig
{
    public double Sensitivity { get; set; } = 0.5;
    public string DetectMode { get; set; } = "auto";
    public bool LaserEnabled { get; set; }
    public bool LidarEnabled { get; set; }
    public bool FastMode { get; set; }
    public double TouchDownScore { get; set; } = 0.6;
    public double TouchUpScore { get; set; } = 0.4;
    public int ConfirmFrames { get; set; } = 2;
    public double WeightReflection { get; set; } = 0.7;
    public double WeightLaser { get; set; } = 1.0;
    public double WeightStereo { get; set; } = 1.0;
    public double ReflectionTouchGapPx { get; set; } = 4.0;
    public double ReflectionReleaseGapPx { get; set; } = 8.0;
    public double ReflectionAutoDisableSec { get; set; } = 10.0;
    public int LaserSaturationLevel { get; set; } = 240;
    public double DwellRadiusMm { get; set; } = 8.0;
    public int DwellClickMs { get; set; } = 600;
    public int DwellDragMs { get; set; } = 600;
    public double FingertipMinConfidence { get; set; } = 0.3;
    public double RoiExpandFrac { get; set; } = 0.08;
    public int LostTrackExtrapolateMs { get; set; } = 100;
    public double MatchGateMm { get; set; } = 80.0;
    public double MatchGateRefDtMs { get; set; } = 16.7;
    public double TouchSlopMm { get; set; } = 4.0;
    public int PalmMaxFingertips { get; set; } = 3;
    public double OutsideMarginFrac { get; set; } = 0.02;
    public double OneEuroMinCutoff { get; set; } = 1.0;
    public double OneEuroBeta { get; set; } = 0.007;
    public double OneEuroDCutoff { get; set; } = 1.0;
    public bool PredictionEnabled { get; set; } = true;
    public double PredictionMs { get; set; } = 8.0;
    public double LidarMaxDistanceMm { get; set; } = 250.0;
    public int UpRepeatPackets { get; set; } = 3;
    public double HeartbeatHz { get; set; } = 10.0;
    public int HostReleaseTimeoutMs { get; set; } = 250;
    public int HostReupdateMs { get; set; } = 16;
    public bool HoverMovesCursor { get; set; }
    public int MacRightClickHoldMs { get; set; } = 600;
    public double MacPinchThreshold { get; set; } = 0.15;
    public bool AutoframeEnabled { get; set; } = true;
    public double AutoframeMaxZoom { get; set; } = 2.0;
    public double AutoframeSafeMargin { get; set; } = 0.03;
    public double AutoframeMinCoverage { get; set; } = 0.25;
    public double AutoframeMinSharpness { get; set; } = 40.0;
    public bool AutoRecalibrateEnabled { get; set; } = true;
    public double DriftThresholdPx { get; set; } = 4.0;
    public double DriftCheckIntervalSec { get; set; } = 2.0;
    public double CalibMaxRmsPx { get; set; } = 2.0;
    public int CalibMinDots { get; set; } = 20;
    public double CalibRansacThresholdPx { get; set; } = 3.0;

    /// <summary>Giới hạn an toàn của Host: không giữ điểm quá 250 ms khi mất gói (spec 7.2).</summary>
    public const int MaxHostReleaseTimeoutMs = 250;

    /// <summary>Thời gian nhả hiệu dụng ở Host, kẹp trong [50, 250] ms.</summary>
    [System.Text.Json.Serialization.JsonIgnore]
    public int EffectiveReleaseTimeoutMs => Math.Clamp(HostReleaseTimeoutMs, 50, MaxHostReleaseTimeoutMs);

    /// <summary>Chu kỳ gửi lại UPDATE hiệu dụng, kẹp trong [4, 100] ms.</summary>
    [System.Text.Json.Serialization.JsonIgnore]
    public int EffectiveReupdateMs => Math.Clamp(HostReupdateMs, 4, 100);

    /// <summary>Tuần tự hoá ra <see cref="JsonObject"/> (camelCase).</summary>
    public JsonObject ToJsonObject()
        => JsonSerializer.SerializeToNode(this, SettingsJson.Options)!.AsObject();

    /// <summary>Bản sao sâu.</summary>
    public TouchConfig Clone() => JsonSerializer.Deserialize<TouchConfig>(JsonSerializer.Serialize(this, SettingsJson.Options), SettingsJson.Options)!;

    /// <summary>
    /// Áp dụng một phần (khoá vắng = giữ nguyên; khoá lạ bỏ qua). Ném <see cref="JsonException"/> nếu sai kiểu.
    /// </summary>
    public TouchConfig Merge(JsonObject? partial)
    {
        var current = ToJsonObject();
        if (partial is not null)
        {
            foreach (var (key, value) in partial)
            {
                if (!current.ContainsKey(key)) continue;
                current[key] = value?.DeepClone();
            }
        }
        return current.Deserialize<TouchConfig>(SettingsJson.Options) ?? throw new JsonException("Null config");
    }
}
