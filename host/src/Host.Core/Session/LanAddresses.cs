using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace TVTouch.Host.Core.Session;

/// <summary>Địa chỉ mạng nội bộ (spec 7.3: Host chỉ lắng nghe trên giao diện LAN).</summary>
public static class LanAddresses
{
    /// <summary>RFC1918 (10/8, 172.16/12, 192.168/16), link-local 169.254/16, loopback 127/8; IPv6 ::1, fe80::/10, fc00::/7.</summary>
    public static bool IsPrivate(IPAddress ip)
    {
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        if (ip.AddressFamily == AddressFamily.InterNetwork)
        {
            var b = ip.GetAddressBytes();
            return b[0] == 10
                || (b[0] == 172 && b[1] >= 16 && b[1] <= 31)
                || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254)
                || b[0] == 127;
        }
        if (ip.AddressFamily == AddressFamily.InterNetworkV6)
        {
            if (IPAddress.IsLoopback(ip) || ip.IsIPv6LinkLocal) return true;
            var b = ip.GetAddressBytes();
            return (b[0] & 0xFE) == 0xFC;
        }
        return false;
    }

    /// <summary>Địa chỉ IPv4 nội bộ của các giao diện đang hoạt động.</summary>
    public static IReadOnlyList<IPAddress> GetLocalPrivateIPv4(bool includeLoopback = true)
    {
        var result = new List<IPAddress>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up && ni.NetworkInterfaceType != NetworkInterfaceType.Loopback) continue;
                if (ni.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    var a = ua.Address;
                    if (a.AddressFamily != AddressFamily.InterNetwork || !IsPrivate(a)) continue;
                    if (!includeLoopback && IPAddress.IsLoopback(a)) continue;
                    if (!result.Contains(a)) result.Add(a);
                }
            }
        }
        catch (NetworkInformationException) { }
        if (includeLoopback && !result.Contains(IPAddress.Loopback)) result.Add(IPAddress.Loopback);
        return result;
    }

    /// <summary>Địa chỉ ưu tiên đưa vào QR: 192.168.x, rồi 10.x/172.x, rồi link-local; null nếu không có.</summary>
    public static IPAddress? PreferredPairingAddress()
    {
        var all = GetLocalPrivateIPv4(includeLoopback: false);
        return all.OrderBy(Rank).FirstOrDefault();

        static int Rank(IPAddress a)
        {
            var b = a.GetAddressBytes();
            if (b[0] == 192) return 0;
            if (b[0] == 10 || b[0] == 172) return 1;
            return 2;
        }
    }
}
