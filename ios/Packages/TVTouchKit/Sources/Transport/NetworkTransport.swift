#if canImport(Network)
import Foundation
import Network
import TVTouchProtocol

// Apple-only adapters from Network.framework to the platform-neutral Transport protocols.
// Every API used here was checked against the official documentation:
// Source: https://developer.apple.com/documentation/network/nwconnection
// Source: https://developer.apple.com/documentation/network/nwconnection/receive(minimumincompletelength:maximumlength:completion:)
// Source: https://developer.apple.com/documentation/network/nwconnection/sendcompletion
// Source: https://developer.apple.com/documentation/network/nwparameters/serviceclass-swift.property
// Source: https://developer.apple.com/documentation/network/nwbrowser/init(for:using:)
// Source: https://developer.apple.com/documentation/network/nwbrowser/browseresultschangedhandler
// Source: https://developer.apple.com/documentation/network/nwtxtrecord/dictionary

extension HostEndpoint {
    /// The equivalent `NWEndpoint`.
    var nwEndpoint: NWEndpoint {
        switch self {
        case .hostPort(let host, let port):
            return .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 47800)
        case .bonjour(let name, let type, let domain):
            return .service(name: name, type: type, domain: domain, interface: nil)
        }
    }
}

/// A TCP `ByteStream` over `NWConnection`.
final class NWByteStream: ByteStream, @unchecked Sendable {
    private let connection: NWConnection

    init(connection: NWConnection) { self.connection = connection }

    func send(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error { cont.resume(throwing: error) } else { cont.resume() }
            })
        }
    }

    func receive() async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[UInt8], Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    cont.resume(returning: [UInt8](data))
                } else if isComplete {
                    cont.resume(throwing: TransportError.closed)
                } else {
                    cont.resume(returning: [])
                }
            }
        }
    }

    func remoteHost() async -> String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        return Self.string(for: host)
    }

    func close() async { connection.cancel() }

    static func string(for host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let a): return "\(a)"
        case .ipv6(let a):
            // Drop a "%iface" scope suffix: NWEndpoint.Host("fe80::1%en0") is accepted again later.
            return "\(a)"
        case .name(let n, _): return n
        @unknown default: return "\(host)"
        }
    }
}

/// Opens TCP connections with `NWConnection`.
public struct NWStreamConnector: ByteStreamConnector {
    public init() {}

    public func connect(to endpoint: HostEndpoint, timeout: Duration) async throws -> any ByteStream {
        let params = NWParameters.tcp
        params.serviceClass = .responsiveData
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 2
            tcp.keepaliveInterval = 1
            tcp.keepaliveCount = 3
        }
        let connection = NWConnection(to: endpoint.nwEndpoint, using: params)
        let queue = DispatchQueue(label: "tvtouch.tcp", qos: .userInitiated)
        let gate = OnceGate()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.fire() { cont.resume() }
                case .failed(let e):
                    if gate.fire() { cont.resume(throwing: TransportError.connectFailed("\(e)")) }
                case .waiting(let e):
                    // `.waiting` = no route right now (Wi-Fi down). Fail fast; the channel's
                    // reconnect loop retries with backoff.
                    if gate.fire() {
                        connection.cancel()
                        cont.resume(throwing: TransportError.connectFailed("waiting: \(e)"))
                    }
                case .cancelled:
                    if gate.fire() { cont.resume(throwing: TransportError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000
                + timeout.components.attoseconds / 1_000_000_000_000_000))) {
                if gate.fire() {
                    connection.cancel()
                    cont.resume(throwing: TransportError.timeout)
                }
            }
        }
        return NWByteStream(connection: connection)
    }
}

/// UDP datagram sink with `serviceClass = .interactiveVoice` (spec §5.5).
public final class NWDatagramSink: DatagramSink, @unchecked Sendable {
    private let connection: NWConnection

    public init(host: String, port: UInt16) {
        let params = NWParameters.udp
        params.serviceClass = .interactiveVoice
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? 47801, using: params)
        connection.start(queue: DispatchQueue(label: "tvtouch.udp", qos: .userInteractive))
    }

    public func send(_ datagram: [UInt8]) async {
        // `.idempotent`: no completion needed; the packet carries full state and the next one
        // supersedes it (spec §5.3), so a dropped datagram needs no retransmission.
        connection.send(content: Data(datagram), completion: .idempotent)
    }

    public func close() async { connection.cancel() }
}

/// Browses `_tvtouch._tcp` services and reads their TXT records.
public final class BonjourBrowser: @unchecked Sendable {
    public static let serviceType = "_tvtouch._tcp"
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "tvtouch.bonjour")

    public init() {}

    /// Starts browsing; `onChange` receives the full current list on every change.
    public func start(onChange: @escaping @Sendable ([DiscoveredHost]) -> Void,
                      onError: @escaping @Sendable (String) -> Void = { _ in }) {
        stop()
        let params = NWParameters()
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { results, _ in
            let hosts: [DiscoveredHost] = results.compactMap { r in
                guard case .service(let name, let type, let domain, _) = r.endpoint else { return nil }
                var txt: [String: String] = [:]
                if case .bonjour(let record) = r.metadata { txt = record.dictionary }
                return DiscoveredHost(serviceName: name, endpoint: .bonjour(name: name, type: type, domain: domain), txt: txt)
            }
            onChange(hosts.sorted { $0.displayName < $1.displayName })
        }
        b.stateUpdateHandler = { state in
            if case .failed(let e) = state { onError("\(e)") }
            if case .waiting(let e) = state { onError("\(e)") }
        }
        b.start(queue: queue)
        browser = b
    }

    public func stop() {
        browser?.cancel()
        browser = nil
    }
}

/// Fires exactly once (guards continuation resumption from several callbacks).
final class OnceGate: @unchecked Sendable {
    private var fired = false
    private let lock = SimpleLock()
    func fire() -> Bool {
        lock.withLock {
            if fired { return false }
            fired = true
            return true
        }
    }
}
#endif
