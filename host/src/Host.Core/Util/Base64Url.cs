namespace TVTouch.Host.Core.Util;

/// <summary>Base64url không padding (RFC 4648 §5), như protocol.md quy ước <c>b64u</c>.</summary>
public static class Base64Url
{
    /// <summary>Mã hoá byte sang chuỗi base64url không padding.</summary>
    public static string Encode(ReadOnlySpan<byte> data)
        => Convert.ToBase64String(data).TrimEnd('=').Replace('+', '-').Replace('/', '_');

    /// <summary>Giải mã base64url (chấp nhận có hoặc không padding). Ném <see cref="FormatException"/> nếu sai.</summary>
    public static byte[] Decode(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        if (text.IndexOfAny(['+', '/']) >= 0)
            throw new FormatException("Not base64url");
        string s = text.TrimEnd('=').Replace('-', '+').Replace('_', '/');
        switch (s.Length % 4)
        {
            case 0: break;
            case 2: s += "=="; break;
            case 3: s += "="; break;
            default: throw new FormatException("Invalid base64url length");
        }
        return Convert.FromBase64String(s);
    }

    /// <summary>Thử giải mã; trả false nếu sai định dạng.</summary>
    public static bool TryDecode(string? text, out byte[] bytes)
    {
        bytes = [];
        if (text is null) return false;
        try { bytes = Decode(text); return true; }
        catch (FormatException) { return false; }
    }
}
