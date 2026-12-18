using System.Net;
using System.Net.NetworkInformation;
using Makaretu.Dns;
using Serilog;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Session;

namespace TVTouch.Host.Core.Discovery;

/// <summary>
/// Quảng bá Bonjour/mDNS <c>_tvtouch._tcp</c> cổng 47800, TXT <c>v=1, name, os, id</c> (protocol.md §1),
/// bằng Makaretu.Dns.Multicast, chỉ trên giao diện có địa chỉ IPv4 nội bộ.
/// </summary>
// Source: https://github.com/richardschneider/net-mdns (ServiceDiscovery.Advertise, ServiceProfile.AddProperty)
public sealed class MdnsAdvertiser : IDisposable
{
    private static readonly ILogger Log = Serilog.Log.ForContext<MdnsAdvertiser>();
    private MulticastService? _mdns;
    private ServiceDiscovery? _sd;
    private ServiceProfile? _profile;

    /// <summary>Bắt đầu quảng bá.</summary>
    public void Start(string instanceName, string hostId, string os, int port = ProtocolConstants.DefaultTcpPort)
    {
        Stop();
        try
        {
            _mdns = new MulticastService(nics => nics.Where(IsLanInterface)) { UseIpv6 = false };
            _sd = new ServiceDiscovery(_mdns);
            var safeName = SanitizeInstance(instanceName);
            _profile = new ServiceProfile(safeName, ProtocolConstants.MdnsServiceType, (ushort)port);
            _profile.AddProperty("v", "1");
            _profile.AddProperty("name", instanceName);
            _profile.AddProperty("os", os);
            _profile.AddProperty("id", hostId);
            _sd.Advertise(_profile);
            _mdns.Start();
            Log.Information("mDNS advertising {Service} as {Instance} on port {Port}", ProtocolConstants.MdnsServiceType, safeName, port);
        }
        catch (Exception ex)
        {
            Log.Error(ex, "mDNS advertising failed (discovery unavailable; manual IP / QR still works)");
            Stop();
        }
    }

    /// <summary>Ngừng quảng bá (gửi goodbye).</summary>
    public void Stop()
    {
        try
        {
            if (_sd is not null && _profile is not null) _sd.Unadvertise(_profile);
        }
        catch (Exception ex) { Log.Debug("mDNS unadvertise failed: {Error}", ex.Message); }
        _sd?.Dispose();
        _mdns?.Stop();
        _mdns?.Dispose();
        _sd = null;
        _mdns = null;
        _profile = null;
    }

    private static bool IsLanInterface(NetworkInterface nic)
    {
        try
        {
            if (nic.OperationalStatus != OperationalStatus.Up || nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) return false;
            return nic.GetIPProperties().UnicastAddresses.Any(a =>
                a.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork && LanAddresses.IsPrivate(a.Address) && !IPAddress.IsLoopback(a.Address));
        }
        catch (NetworkInformationException) { return false; }
    }

    /// <summary>Tên instance DNS-SD: tối đa 63 byte, bỏ dấu chấm.</summary>
    public static string SanitizeInstance(string name)
    {
        var s = string.IsNullOrWhiteSpace(name) ? "TVTouch Host" : name.Replace('.', ' ').Trim();
        while (System.Text.Encoding.UTF8.GetByteCount(s) > 63) s = s[..^1];
        return s;
    }

    /// <inheritdoc />
    public void Dispose() => Stop();
}
