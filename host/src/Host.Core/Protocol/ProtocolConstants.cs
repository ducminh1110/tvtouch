namespace TVTouch.Host.Core.Protocol;

/// <summary>Hằng số giao thức v1 (protocol.md).</summary>
public static class ProtocolConstants
{
    /// <summary>Phiên bản giao thức.</summary>
    public const int Version = 1;
    /// <summary>Cổng TCP mặc định (§1).</summary>
    public const int DefaultTcpPort = 47800;
    /// <summary>Cổng UDP mặc định (§1).</summary>
    public const int DefaultUdpPort = 47801;
    /// <summary>Tên dịch vụ mDNS.</summary>
    public const string MdnsServiceType = "_tvtouch._tcp";
    /// <summary>Độ dài tối đa của một khung TCP (§3.1).</summary>
    public const int MaxFrameLength = 1_048_576;
    /// <summary>Magic gói UDP ("TT").</summary>
    public const ushort UdpMagic = 0x5454;
    /// <summary>Kích thước phần đầu gói UDP bản rõ (magic..count).</summary>
    public const int UdpHeaderLength = 17;
    /// <summary>Độ dài AAD (magic, version, flags, seq).</summary>
    public const int UdpAadLength = 8;
    /// <summary>Kích thước một điểm chạm.</summary>
    public const int UdpPointLength = 10;
    /// <summary>Số điểm tối đa.</summary>
    public const int UdpMaxPoints = 10;
    /// <summary>ID điểm tối đa.</summary>
    public const int UdpMaxPointId = 9;
    /// <summary>Kích thước tag Poly1305.</summary>
    public const int TagLength = 16;
    /// <summary>Kích thước nonce ChaCha20-Poly1305.</summary>
    public const int NonceLength = 12;
    /// <summary>Độ dài datagram mã hoá nhỏ nhất (8 + 9 + 16).</summary>
    public const int UdpMinDatagram = 33;
    /// <summary>Độ dài datagram mã hoá lớn nhất (33 + 100).</summary>
    public const int UdpMaxDatagram = 133;
    /// <summary>Độ dài nonce phiên (byte).</summary>
    public const int SessionNonceLength = 16;
    /// <summary>Độ dài bí mật ghép đôi (byte).</summary>
    public const int PairingSecretLength = 32;
}
