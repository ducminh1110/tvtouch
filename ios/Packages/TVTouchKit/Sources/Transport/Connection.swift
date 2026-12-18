import Foundation
import TVTouchProtocol

/// Where to reach a Host.
public enum HostEndpoint: Sendable, Hashable, CustomStringConvertible {
    /// IP/hostname and TCP port (manual entry, pairing QR, last known address).
    case hostPort(host: String, port: UInt16)
    /// A Bonjour service instance (`_tvtouch._tcp`), resolved by the connector.
    case bonjour(name: String, type: String, domain: String)

    public var description: String {
        switch self {
        case .hostPort(let h, let p): return "\(h):\(p)"
        case .bonjour(let n, let t, let d): return "\(n).\(t)\(d)"
        }
    }
}

/// A connected, reliable byte stream (a TCP connection). Implemented with `NWConnection` on
/// Apple platforms and with in-memory pipes in tests.
public protocol ByteStream: Sendable {
    /// Sends all bytes (suspends until handed to the OS).
    func send(_ bytes: [UInt8]) async throws
    /// Receives the next chunk of bytes; throws `TransportError.closed` at end of stream.
    func receive() async throws -> [UInt8]
    /// IP address of the peer once connected (used to address the UDP channel).
    func remoteHost() async -> String?
    /// Closes the stream. Pending `receive` calls throw.
    func close() async
}

/// Opens byte streams to Host endpoints.
public protocol ByteStreamConnector: Sendable {
    func connect(to endpoint: HostEndpoint, timeout: Duration) async throws -> any ByteStream
}

/// Transport-level errors.
public enum TransportError: Error, Sendable, Equatable {
    case closed
    case timeout
    case connectFailed(String)
    case frameTooLarge
    case protocolViolation(String)
}

/// One TCP connection speaking the TVTouch framing: plaintext frames until keys exist, then
/// ChaCha20-Poly1305 frames. Serializes sends; reads frames in order.
public actor FramedConnection {
    private let stream: any ByteStream
    private var decoder = FrameDecoder()
    private var cipher: TCPFrameCipher?

    public init(stream: any ByteStream) { self.stream = stream }

    /// Switches to encrypted frames (after key derivation).
    public func enableEncryption(_ cipher: TCPFrameCipher) { self.cipher = cipher }

    public var isEncrypted: Bool { cipher != nil }

    /// Sends one frame; encrypts when encryption is enabled.
    public func send(_ json: Data) async throws {
        let body: [UInt8]
        if let cipher { body = try cipher.seal(Array(json)) } else { body = Array(json) }
        try await stream.send(FrameCodec.frame(body))
    }

    /// Receives the next frame's JSON (decrypted when encryption is enabled).
    public func receive() async throws -> Data {
        while true {
            do {
                if let body = try decoder.nextFrame() {
                    if let cipher { return Data(try cipher.open(body)) }
                    return Data(body)
                }
            } catch is FrameCodec.FrameError {
                throw TransportError.frameTooLarge
            }
            let chunk = try await stream.receive()
            if chunk.isEmpty { throw TransportError.closed }
            decoder.append(chunk)
        }
    }

    public func remoteHost() async -> String? { await stream.remoteHost() }

    public func close() async { await stream.close() }
}

/// Retry delays after the control connection drops (spec §7.2: reconnect within ≤ 3 s after
/// Wi-Fi returns). Delays grow 0.2 → 0.4 → 0.8 → 1.0 s and stay at 1.0 s, so once the network
/// is back the next attempt starts at most 1 s later and the handshake takes ~1 RTT more.
public struct ReconnectPolicy: Sendable, Equatable {
    public var initialDelay: Double = 0.2
    public var multiplier: Double = 2
    public var maxDelay: Double = 1.0

    public init(initialDelay: Double = 0.2, multiplier: Double = 2, maxDelay: Double = 1.0) {
        self.initialDelay = initialDelay
        self.multiplier = multiplier
        self.maxDelay = maxDelay
    }

    /// Delay in seconds before attempt number `attempt` (1-based).
    public func delay(forAttempt attempt: Int) -> Double {
        guard attempt > 1 else { return initialDelay }
        var d = initialDelay
        for _ in 1..<attempt {
            d *= multiplier
            if d >= maxDelay { return maxDelay }
        }
        return min(d, maxDelay)
    }
}

/// A Host found via Bonjour (`_tvtouch._tcp`, TXT `v=1 name=… os=… id=…`, protocol.md §1).
public struct DiscoveredHost: Sendable, Hashable, Identifiable {
    public var serviceName: String
    public var endpoint: HostEndpoint
    public var protocolVersion: Int?
    public var displayName: String
    public var os: String?
    public var hostId: String?

    public var id: String { hostId ?? serviceName }

    public init(serviceName: String, endpoint: HostEndpoint, txt: [String: String]) {
        self.serviceName = serviceName
        self.endpoint = endpoint
        protocolVersion = txt["v"].flatMap(Int.init)
        let n = txt["name"] ?? ""
        displayName = n.isEmpty ? serviceName : n
        os = txt["os"]
        hostId = txt["id"].flatMap { PairingURI.isValidHostId($0) ? $0.lowercased() : nil }
    }

    /// `true` when the Host speaks protocol v1 (or does not say).
    public var isCompatible: Bool { protocolVersion == nil || protocolVersion == 1 }
}
