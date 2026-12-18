using System.Globalization;
using System.Net;
using System.Text;
using TVTouch.Host.Core.Util;

namespace TVTouch.Host.Core.Protocol;

/// <summary>
/// URI ghép đôi QR (protocol.md §2.1):
/// <c>tvtouch://pair?h=&lt;ipv4&gt;:47800&amp;id=&lt;hostId&gt;&amp;k=&lt;b64u(32 byte)&gt;&amp;n=&lt;tên, percent-encoded&gt;</c>.
/// </summary>
public sealed record PairingUri(string Host, int Port, string HostId, byte[] Secret, string? Name)
{
    /// <summary>Tiền tố.</summary>
    public const string Prefix = "tvtouch://pair?";

    /// <summary>Dựng chuỗi URI (n tuỳ chọn, percent-encoded UTF-8).</summary>
    public string Build()
    {
        var sb = new StringBuilder(Prefix);
        sb.Append("h=").Append(Host).Append(':').Append(Port.ToString(CultureInfo.InvariantCulture));
        sb.Append("&id=").Append(HostId);
        sb.Append("&k=").Append(Base64Url.Encode(Secret));
        if (!string.IsNullOrEmpty(Name)) sb.Append("&n=").Append(Uri.EscapeDataString(Name));
        return sb.ToString();
    }

    /// <inheritdoc />
    public override string ToString() => $"tvtouch://pair?h={Host}:{Port}&id={HostId}&k=<redacted>";

    /// <summary>Phân tích URI; trả false nếu sai.</summary>
    public static bool TryParse(string? uri, out PairingUri? result)
    {
        result = null;
        if (uri is null || !uri.StartsWith(Prefix, StringComparison.OrdinalIgnoreCase)) return false;
        string? h = null, id = null, k = null, n = null;
        foreach (var part in uri[Prefix.Length..].Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = part.IndexOf('=');
            if (eq <= 0) continue;
            string key = part[..eq];
            string val;
            try { val = Uri.UnescapeDataString(part[(eq + 1)..]); }
            catch (UriFormatException) { return false; }
            switch (key)
            {
                case "h": h = val; break;
                case "id": id = val; break;
                case "k": k = val; break;
                case "n": n = val; break;
            }
        }
        if (h is null || id is null || k is null) return false;
        int colon = h.LastIndexOf(':');
        if (colon <= 0 || !int.TryParse(h[(colon + 1)..], NumberStyles.None, CultureInfo.InvariantCulture, out int port) || port is <= 0 or > 65535)
            return false;
        string host = h[..colon];
        if (!IPAddress.TryParse(host, out var ip) || ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) return false;
        if (!Base64Url.TryDecode(k, out var secret) || secret.Length != ProtocolConstants.PairingSecretLength) return false;
        if (id.Length != 16 || !id.All(Uri.IsHexDigit)) return false;
        result = new PairingUri(host, port, id, secret, n);
        return true;
    }
}
