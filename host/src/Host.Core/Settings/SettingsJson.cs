using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace TVTouch.Host.Core.Settings;

/// <summary>Tuỳ chọn JSON cho tệp cài đặt (camelCase, enum dạng chuỗi).</summary>
public static class SettingsJson
{
    /// <summary>Tuỳ chọn dùng chung.</summary>
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    };

    /// <summary>Ghi tệp nguyên tử (tệp tạm + đổi tên).</summary>
    public static void WriteAtomic(string path, string content, UnixFileMode? unixMode = null)
    {
        var dir = Path.GetDirectoryName(Path.GetFullPath(path))!;
        Directory.CreateDirectory(dir);
        var tmp = Path.Combine(dir, "." + Path.GetFileName(path) + "." + Guid.NewGuid().ToString("N")[..8] + ".tmp");
        File.WriteAllText(tmp, content);
        if (unixMode is { } mode && !OperatingSystem.IsWindows())
            File.SetUnixFileMode(tmp, mode);
        File.Move(tmp, path, overwrite: true);
    }
}
