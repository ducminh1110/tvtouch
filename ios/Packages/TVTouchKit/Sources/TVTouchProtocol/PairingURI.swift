import Foundation

/// The pairing QR shown by the Host (protocol.md §2.1):
/// `tvtouch://pair?h=<ipv4>:47800&id=<hostId>&k=<b64u(32-byte secret)>&n=<name, percent-encoded>`.
public struct PairingURI: Sendable, Equatable {
    public static let defaultTCPPort: UInt16 = 47800
    public static let defaultUDPPort: UInt16 = 47801

    public var host: String
    public var port: UInt16
    /// 16 lower-case hex characters.
    public var hostId: String
    /// One-time 32-byte pairing secret.
    public var secret: [UInt8]
    /// Optional Host name.
    public var name: String?

    public enum ParseError: Error, Sendable, Equatable {
        case scheme, missingHost, badPort, badHostId, badSecret
    }

    public init(host: String, port: UInt16 = PairingURI.defaultTCPPort, hostId: String, secret: [UInt8], name: String?) {
        self.host = host
        self.port = port
        self.hostId = hostId
        self.secret = secret
        self.name = name
    }

    /// Parses a scanned QR string.
    public static func parse(_ string: String) throws(ParseError) -> PairingURI {
        guard let comps = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme?.lowercased() == "tvtouch", comps.host?.lowercased() == "pair" else { throw .scheme }
        let items = comps.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }

        guard let h = value("h"), !h.isEmpty else { throw .missingHost }
        let host: String
        var port = defaultTCPPort
        if let colon = h.lastIndex(of: ":") {
            host = String(h[..<colon])
            guard let p = UInt16(h[h.index(after: colon)...]), p > 0 else { throw .badPort }
            port = p
        } else {
            host = h
        }
        guard !host.isEmpty else { throw .missingHost }

        guard let id = value("id"), Self.isValidHostId(id) else { throw .badHostId }
        guard let k = value("k"), let secret = Base64URL.decode(k), secret.count == 32 else { throw .badSecret }
        let name = value("n").flatMap { $0.isEmpty ? nil : $0 }
        return PairingURI(host: host, port: port, hostId: id.lowercased(), secret: [UInt8](secret), name: name)
    }

    /// Builds the URI string (used by tests and the simulator).
    public func uriString() -> String {
        var s = "tvtouch://pair?h=\(host):\(port)&id=\(hostId)&k=\(Base64URL.encode(secret))"
        if let name, let enc = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            s += "&n=\(enc)"
        }
        return s
    }

    /// `hostId` is 16 hex characters (8 random bytes, protocol.md §1).
    public static func isValidHostId(_ id: String) -> Bool {
        id.count == 16 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }
}
