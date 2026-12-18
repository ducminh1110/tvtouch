using System.Text.Json;

namespace TVTouch.Host.Tests;

/// <summary>Tìm thư mục protocol/test-vectors bằng cách đi ngược lên từ thư mục chạy test.</summary>
public static class TestVectors
{
    private static readonly Lazy<string> DirLazy = new(() =>
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null)
        {
            var candidate = Path.Combine(dir.FullName, "protocol", "test-vectors");
            if (Directory.Exists(candidate)) return candidate;
            dir = dir.Parent;
        }
        throw new DirectoryNotFoundException("protocol/test-vectors not found above " + AppContext.BaseDirectory);
    });

    public static string Dir => DirLazy.Value;

    public static JsonElement Load(string name)
    {
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(Dir, name)));
        return doc.RootElement.Clone();
    }

    public static byte[] Hex(string hex) => Convert.FromHexString(hex);
    public static string ToHex(ReadOnlySpan<byte> b) => Convert.ToHexString(b).ToLowerInvariant();
}
