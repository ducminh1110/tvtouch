import Foundation
import TVTouchProtocol

/// Secure storage of small secrets by account name (Keychain on Apple platforms).
public protocol SecretStore: Sendable {
    func read(account: String) throws -> Data?
    func write(_ data: Data, account: String) throws
    func delete(account: String) throws
    func allAccounts() throws -> [String]
}

/// Non-persistent store for tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var items: [String: Data] = [:]
    private let lock = SimpleLock()
    public init() {}
    public func read(account: String) throws -> Data? { lock.withLock { items[account] } }
    public func write(_ data: Data, account: String) throws { lock.withLock { items[account] = data } }
    public func delete(account: String) throws { lock.withLock { _ = items.removeValue(forKey: account) } }
    public func allAccounts() throws -> [String] { lock.withLock { Array(items.keys) } }
}

/// A paired Host as remembered by the Sensor.
public struct PairedHost: Codable, Sendable, Equatable, Identifiable {
    public var hostId: String
    public var hostName: String
    /// Last IP/hostname that worked (for reconnecting without Bonjour).
    public var lastHost: String?
    public var lastPort: UInt16?
    public var pairedAt: Date
    public var lastConnectedAt: Date?

    public var id: String { hostId }

    public init(hostId: String, hostName: String, lastHost: String?, lastPort: UInt16?, pairedAt: Date = Date(),
                lastConnectedAt: Date? = nil) {
        self.hostId = hostId
        self.hostName = hostName
        self.lastHost = lastHost
        self.lastPort = lastPort
        self.pairedAt = pairedAt
        self.lastConnectedAt = lastConnectedAt
    }
}

/// Pairing secrets (`hostId → secret`, protocol.md §2.3) and the device identity, stored in a
/// `SecretStore` (Keychain). Secrets are never logged.
public final class PairingStore: @unchecked Sendable {
    private struct Item: Codable {
        var host: PairedHost
        var secret: String // b64u
    }

    private static let deviceIdAccount = "deviceId"
    private static let hostPrefix = "host."
    private let store: any SecretStore
    private let lock = SimpleLock()

    public init(store: any SecretStore) { self.store = store }

    /// The Sensor's `deviceId` (lower-case UUID), created on first use.
    public func deviceId() -> String {
        lock.withLock {
            if let d = try? store.read(account: Self.deviceIdAccount),
               let s = String(data: d, encoding: .utf8), UUID(uuidString: s) != nil {
                return s
            }
            let s = UUID().uuidString.lowercased()
            try? store.write(Data(s.utf8), account: Self.deviceIdAccount)
            return s
        }
    }

    /// Stores/updates a pairing.
    public func save(_ host: PairedHost, secret: [UInt8]) throws {
        let item = Item(host: host, secret: Base64URL.encode(secret))
        let data = try JSONEncoder().encode(item)
        try lock.withLock { try store.write(data, account: Self.hostPrefix + host.hostId) }
    }

    /// Updates the metadata (address, name, last connection) of an existing pairing.
    public func updateMetadata(_ host: PairedHost) throws {
        guard let secret = secret(for: host.hostId) else { return }
        try save(host, secret: secret)
    }

    public func secret(for hostId: String) -> [UInt8]? {
        item(for: hostId).flatMap { Base64URL.decode($0.secret).map(Array.init) }
    }

    public func host(for hostId: String) -> PairedHost? { item(for: hostId)?.host }

    public func allHosts() -> [PairedHost] {
        let accounts = lock.withLock { (try? store.allAccounts()) ?? [] }
        return accounts.filter { $0.hasPrefix(Self.hostPrefix) }
            .compactMap { host(for: String($0.dropFirst(Self.hostPrefix.count))) }
            .sorted { ($0.lastConnectedAt ?? $0.pairedAt) > ($1.lastConnectedAt ?? $1.pairedAt) }
    }

    public func remove(hostId: String) throws {
        try lock.withLock { try store.delete(account: Self.hostPrefix + hostId) }
    }

    private func item(for hostId: String) -> Item? {
        lock.withLock {
            guard let d = try? store.read(account: Self.hostPrefix + hostId.lowercased()) else { return nil }
            return try? JSONDecoder().decode(Item.self, from: d)
        }
    }
}
