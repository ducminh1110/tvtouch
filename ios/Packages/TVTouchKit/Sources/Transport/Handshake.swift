import Foundation
import TVTouchProtocol

/// The secret used to open a session.
public struct PairingCredential: Sendable {
    public var mode: PairingMode
    /// 32-byte pairing secret (known secret, QR secret, or code-derived secret).
    public var secret: [UInt8]
    /// Host id we expect in `session_init_ack` (always known for `known`/`qr`, from the
    /// Bonjour TXT record for `code` when available).
    public var expectedHostId: String?

    public init(mode: PairingMode, secret: [UInt8], expectedHostId: String?) {
        self.mode = mode
        self.secret = secret
        self.expectedHostId = expectedHostId
    }

    /// Credential from a scanned pairing QR.
    public static func qr(_ uri: PairingURI) -> PairingCredential {
        PairingCredential(mode: .qr, secret: uri.secret, expectedHostId: uri.hostId)
    }

    /// Credential from a 6-digit code (protocol.md §2.2). Needs the hostId (from Bonjour TXT).
    public static func code(_ code: String, hostId: String) -> PairingCredential {
        PairingCredential(mode: .code, secret: CodePairing.pairingSecret(code: code, hostId: hostId), expectedHostId: hostId)
    }
}

/// Identity of this Sensor.
public struct DeviceIdentity: Sendable, Equatable {
    /// Lower-case UUID string, generated once and kept in the Keychain.
    public var deviceId: String
    public var deviceName: String
    public init(deviceId: String, deviceName: String) {
        self.deviceId = deviceId
        self.deviceName = deviceName
    }
}

/// Why a handshake failed.
public enum HandshakeError: Error, Sendable, Equatable {
    /// Host answered `error{code}` (`unknown_device`, `rate_limited`, `no_pairing_offer`, `version`).
    case rejected(code: String, message: String?)
    /// The Host id differs from the one we paired with / scanned.
    case hostMismatch(expected: String, actual: String)
    /// Host's key_confirm MAC is wrong, or Host closed the connection after ours (wrong secret).
    case keyConfirmationFailed
    /// User on the Host pressed "deny".
    case denied
    case unexpectedMessage(String)
    case malformed(String)
}

/// Result of a successful handshake.
public struct SessionInfo: Sendable {
    public var keys: SessionKeys
    public var hostId: String
    public var hostName: String
    public var helloAck: HelloAck
    /// New long-term secret from `pair_complete` (qr/code modes) — must be stored by the caller.
    public var newPairingSecret: [UInt8]?
    /// The credential that should be used for the next connection (`known` + current secret).
    public var nextCredential: PairingCredential
    /// Messages that arrived before `hello_ack` (e.g. an early `config`).
    public var earlyMessages: [ControlMessage]
    /// Peer IP for the UDP channel.
    public var remoteHost: String?
}

/// Client side of the session handshake, protocol.md §3.2 steps 1–7.
public enum Handshake {
    /// Runs the whole handshake on `connection`.
    /// - Parameters:
    ///   - encoder: id/ts stamping for encrypted messages (continues to be used by the session).
    ///   - hello: our `hello` (id/ts are assigned here).
    ///   - onPairPending: called when the Host waits for the user to press "Allow".
    public static func perform(
        on connection: FramedConnection,
        identity: DeviceIdentity,
        credential: PairingCredential,
        hello: Hello,
        encoder: inout ControlMessageEncoder,
        nonceSensor: [UInt8] = SecureRandom.bytes(16),
        onPairPending: @Sendable (String?) -> Void = { _ in }
    ) async throws -> SessionInfo {
        // 1. session_init (plaintext)
        let initMsg = SessionInit(deviceId: identity.deviceId, deviceName: identity.deviceName,
                                  nonce: Base64URL.encode(nonceSensor), pairing: credential.mode)
        try await connection.send(ControlMessageEncoder.encodeHandshake(initMsg))

        // 2. session_init_ack or error (plaintext)
        let ack: SessionInitAck
        switch try ControlMessage.decode(await connection.receive()) {
        case .sessionInitAck(let a): ack = a
        case .error(let e): throw HandshakeError.rejected(code: e.code, message: e.message)
        case let other: throw HandshakeError.unexpectedMessage(other.typeName)
        }
        guard ack.v == 1 else { throw HandshakeError.rejected(code: ErrorMessage.version, message: nil) }
        guard let nonceHost = Base64URL.decode(ack.nonce).map(Array.init), nonceHost.count == 16 else {
            throw HandshakeError.malformed("session_init_ack.nonce")
        }
        let hostId = ack.hostId.lowercased()
        if let expected = credential.expectedHostId?.lowercased(), expected != hostId {
            throw HandshakeError.hostMismatch(expected: expected, actual: hostId)
        }

        // 3. key derivation
        let keys = try SessionKeys.derive(pairingSecret: credential.secret, nonceSensor: nonceSensor, nonceHost: nonceHost)
        await connection.enableEncryption(TCPFrameCipher(keys: keys))

        // 4. our key_confirm
        let tS = SessionKeys.transcript(role: .sensor, nonceSensor: nonceSensor, nonceHost: nonceHost,
                                        hostId: ack.hostId, deviceId: identity.deviceId)
        try await connection.send(encoder.encode(KeyConfirm(mac: Base64URL.encode(keys.confirmationMAC(transcript: tS)))).data)

        // 5. Host's key_confirm
        let tH = SessionKeys.transcript(role: .host, nonceSensor: nonceSensor, nonceHost: nonceHost,
                                        hostId: ack.hostId, deviceId: identity.deviceId)
        let hostConfirm: ControlMessage
        do {
            hostConfirm = try ControlMessage.decode(await connection.receive())
        } catch {
            // Host closes the connection when our MAC is wrong (protocol.md §3.2 step 5).
            throw HandshakeError.keyConfirmationFailed
        }
        switch hostConfirm {
        case .keyConfirm(let kc):
            guard let mac = Base64URL.decode(kc.mac).map(Array.init),
                  keys.verifyConfirmationMAC(mac, transcript: tH) else { throw HandshakeError.keyConfirmationFailed }
        case .error(let e): throw HandshakeError.rejected(code: e.code, message: e.message)
        case let other: throw HandshakeError.unexpectedMessage(other.typeName)
        }

        // 6. pairing completion (qr/code)
        var newSecret: [UInt8]?
        var hostName = ack.hostName
        var early: [ControlMessage] = []
        if credential.mode != .known {
            pairing: while true {
                let m = try ControlMessage.decode(await connection.receive())
                switch m {
                case .pairPending(let p): onPairPending(p.message)
                case .pairComplete(let pc):
                    guard pc.hostId.lowercased() == hostId else {
                        throw HandshakeError.hostMismatch(expected: hostId, actual: pc.hostId)
                    }
                    guard let s = Base64URL.decode(pc.secret).map(Array.init), s.count == 32 else {
                        throw HandshakeError.malformed("pair_complete.secret")
                    }
                    newSecret = s
                    if !pc.hostName.isEmpty { hostName = pc.hostName }
                    break pairing
                case .bye(let b):
                    if b.reason == "denied" { throw HandshakeError.denied }
                    throw HandshakeError.unexpectedMessage("bye(\(b.reason ?? ""))")
                case .error(let e): throw HandshakeError.rejected(code: e.code, message: e.message)
                case .ping, .config, .unknown: early.append(m)
                default: throw HandshakeError.unexpectedMessage(m.typeName)
                }
            }
        }

        // 7. hello / hello_ack
        try await connection.send(encoder.encode(hello).data)
        var helloAck: HelloAck?
        while helloAck == nil {
            let m = try ControlMessage.decode(await connection.receive())
            switch m {
            case .helloAck(let h): helloAck = h
            case .error(let e): throw HandshakeError.rejected(code: e.code, message: e.message)
            case .bye(let b): throw HandshakeError.unexpectedMessage("bye(\(b.reason ?? ""))")
            default: early.append(m)
            }
        }

        let secretForNext = newSecret ?? credential.secret
        return SessionInfo(
            keys: keys, hostId: hostId, hostName: hostName, helloAck: helloAck!,
            newPairingSecret: newSecret,
            nextCredential: PairingCredential(mode: .known, secret: secretForNext, expectedHostId: hostId),
            earlyMessages: early,
            remoteHost: await connection.remoteHost())
    }
}
