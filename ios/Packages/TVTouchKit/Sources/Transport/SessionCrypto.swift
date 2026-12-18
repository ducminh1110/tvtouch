import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import TVTouchProtocol

/// Errors of the session crypto layer. None of them carries key material.
public enum SessionCryptoError: Error, Sendable, Equatable {
    case badKeyLength
    case badNonceLength
    case datagramTooShort
    case datagramTooLong
    case authenticationFailed
    case frameTooShort
    case malformedPacket(TouchPacketError)
}

/// Role byte in the key-confirmation transcript (protocol.md §3.3).
public enum HandshakeRole: UInt8, Sendable {
    case sensor = 0x53 // 'S'
    case host = 0x48   // 'H'
}

/// Keys derived for one session (protocol.md §3.3, DECISIONS P4).
///
/// `okm = HKDF-SHA256(ikm = pairingSecret, salt = nonceSensor‖nonceHost, info = "tvtouch v1 session", L = 100)`
/// split as `tcpKey = okm[0..32)`, `udpKey = okm[32..64)`, `confirmKey = okm[64..96)`, `udpSalt = okm[96..100)`.
///
/// Raw key bytes are stored (and `SymmetricKey`s built on use) so the type is `Sendable` with
/// both CryptoKit and swift-crypto, whose `SymmetricKey` is not `Sendable`.
public struct SessionKeys: Sendable {
    public let tcpKeyBytes: [UInt8]
    public let udpKeyBytes: [UInt8]
    public let confirmKeyBytes: [UInt8]
    /// 4 bytes, prefix of every UDP nonce.
    public let udpSalt: [UInt8]

    public var tcpKey: SymmetricKey { SymmetricKey(data: tcpKeyBytes) }
    public var udpKey: SymmetricKey { SymmetricKey(data: udpKeyBytes) }
    public var confirmKey: SymmetricKey { SymmetricKey(data: confirmKeyBytes) }

    public static let info = Array("tvtouch v1 session".utf8)
    public static let outputLength = 100

    public init(tcpKey: [UInt8], udpKey: [UInt8], confirmKey: [UInt8], udpSalt: [UInt8]) {
        self.tcpKeyBytes = tcpKey
        self.udpKeyBytes = udpKey
        self.confirmKeyBytes = confirmKey
        self.udpSalt = udpSalt
    }

    /// Derives the session keys. `pairingSecret` must be 32 bytes, each nonce 16 bytes.
    public static func derive(pairingSecret: [UInt8], nonceSensor: [UInt8], nonceHost: [UInt8]) throws -> SessionKeys {
        let okm = try deriveOKM(pairingSecret: pairingSecret, nonceSensor: nonceSensor, nonceHost: nonceHost)
        return SessionKeys(
            tcpKey: Array(okm[0..<32]),
            udpKey: Array(okm[32..<64]),
            confirmKey: Array(okm[64..<96]),
            udpSalt: Array(okm[96..<100]))
    }

    /// The raw 100-byte HKDF output (exposed for test vectors).
    public static func deriveOKM(pairingSecret: [UInt8], nonceSensor: [UInt8], nonceHost: [UInt8]) throws -> [UInt8] {
        guard pairingSecret.count == 32 else { throw SessionCryptoError.badKeyLength }
        guard nonceSensor.count == 16, nonceHost.count == 16 else { throw SessionCryptoError.badNonceLength }
        // Source: https://developer.apple.com/documentation/cryptokit/hkdf/derivekey(inputkeymaterial:salt:info:outputbytecount:)
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingSecret),
            salt: nonceSensor + nonceHost,
            info: info,
            outputByteCount: outputLength)
        return key.withUnsafeBytes { Array($0) }
    }

    /// `transcript(role) = "tvtouch v1 confirm" ‖ role ‖ nonceSensor ‖ nonceHost ‖ hostId ‖ 0x00 ‖ deviceId`.
    public static func transcript(role: HandshakeRole, nonceSensor: [UInt8], nonceHost: [UInt8],
                                  hostId: String, deviceId: String) -> [UInt8] {
        var t = Array("tvtouch v1 confirm".utf8)
        t.append(role.rawValue)
        t += nonceSensor
        t += nonceHost
        t += Array(hostId.utf8)
        t.append(0)
        t += Array(deviceId.utf8)
        return t
    }

    /// `HMAC-SHA256(confirmKey, transcript)`.
    public func confirmationMAC(transcript: [UInt8]) -> [UInt8] {
        // Source: https://developer.apple.com/documentation/cryptokit/hmac/authenticationcode(for:using:)
        Array(HMAC<SHA256>.authenticationCode(for: transcript, using: confirmKey))
    }

    /// Verifies a peer's MAC in constant time.
    public func verifyConfirmationMAC(_ mac: [UInt8], transcript: [UInt8]) -> Bool {
        ConstantTime.equal(mac, confirmationMAC(transcript: transcript))
    }
}

/// Six-digit code pairing (protocol.md §2.2):
/// `pairingSecret = HKDF-SHA256(ikm = code, salt = hostId, info = "tvtouch v1 code pairing", L = 32)`.
public enum CodePairing {
    public static let info = Array("tvtouch v1 code pairing".utf8)

    /// `true` when `code` is exactly six ASCII digits.
    public static func isValidCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    public static func pairingSecret(code: String, hostId: String) -> [UInt8] {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Array(code.utf8)),
            salt: Array(hostId.utf8),
            info: info,
            outputByteCount: 32)
        return key.withUnsafeBytes { Array($0) }
    }
}

/// Constant-time comparison (no early exit on the first differing byte).
public enum ConstantTime {
    public static func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }
}

/// Seals/opens UDP touch datagrams (protocol.md §5):
/// `aad = bytes[0..8)`, `plaintext = bytes[8..)`, `nonce = udpSalt ‖ u64le(seq)`,
/// `datagram = aad ‖ ChaCha20-Poly1305(udpKey, nonce, plaintext, aad) ‖ tag`.
public struct UDPPacketCipher: Sendable {
    public static let tagSize = 16
    /// Smallest valid datagram: 8 + 9 + 16.
    public static let minDatagramSize = 33
    /// Largest valid datagram: 8 + 9 + 100 + 16.
    public static let maxDatagramSize = 133

    private let keyBytes: [UInt8]
    private let salt: [UInt8]
    private var key: SymmetricKey { SymmetricKey(data: keyBytes) }

    public init(keys: SessionKeys) {
        self.keyBytes = keys.udpKeyBytes
        self.salt = keys.udpSalt
    }

    public init(udpKey: [UInt8], udpSalt: [UInt8]) throws {
        guard udpKey.count == 32 else { throw SessionCryptoError.badKeyLength }
        guard udpSalt.count == 4 else { throw SessionCryptoError.badNonceLength }
        keyBytes = udpKey
        salt = udpSalt
    }

    /// The 12-byte nonce for `seq`.
    public func nonce(seq: UInt32) -> [UInt8] {
        var n = salt
        var s = UInt64(seq).littleEndian
        withUnsafeBytes(of: &s) { n.append(contentsOf: $0) }
        return n
    }

    /// Encrypts an encoded plaintext packet (`TouchPacket.encoded()`).
    public func seal(plaintextPacket p: [UInt8]) throws -> [UInt8] {
        guard p.count >= TouchPacket.headerSize else { throw SessionCryptoError.datagramTooShort }
        let aad = p[0..<TouchPacket.aadSize]
        let seq = UInt32(p[4]) | UInt32(p[5]) << 8 | UInt32(p[6]) << 16 | UInt32(p[7]) << 24
        // Source: https://developer.apple.com/documentation/cryptokit/chachapoly/seal(_:using:nonce:authenticating:)
        let box = try ChaChaPoly.seal(p[TouchPacket.aadSize...], using: key,
                                      nonce: ChaChaPoly.Nonce(data: nonce(seq: seq)), authenticating: aad)
        var out = [UInt8]()
        out.reserveCapacity(p.count + Self.tagSize)
        out += aad
        out += box.ciphertext
        out += box.tag
        return out
    }

    /// Encodes and encrypts a packet.
    public func seal(_ packet: TouchPacket) throws -> [UInt8] {
        try seal(plaintextPacket: packet.encoded())
    }

    /// Decrypts a datagram back to the plaintext packet bytes (length rules of protocol.md §5 rule 1–2).
    public func open(datagram d: [UInt8]) throws -> [UInt8] {
        guard d.count >= Self.minDatagramSize else { throw SessionCryptoError.datagramTooShort }
        guard d.count <= Self.maxDatagramSize else { throw SessionCryptoError.datagramTooLong }
        let aad = d[0..<TouchPacket.aadSize]
        let seq = UInt32(d[4]) | UInt32(d[5]) << 8 | UInt32(d[6]) << 16 | UInt32(d[7]) << 24
        let ct = d[TouchPacket.aadSize..<(d.count - Self.tagSize)]
        let tag = d[(d.count - Self.tagSize)...]
        do {
            // Source: https://developer.apple.com/documentation/cryptokit/chachapoly/sealedbox/init(nonce:ciphertext:tag:)
            let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce(seq: seq)), ciphertext: ct, tag: tag)
            let plain = try ChaChaPoly.open(box, using: key, authenticating: aad)
            return Array(aad) + Array(plain)
        } catch {
            throw SessionCryptoError.authenticationFailed
        }
    }

    /// Decrypts and decodes a datagram.
    public func openPacket(datagram: [UInt8]) throws -> TouchPacket {
        let plain = try open(datagram: datagram)
        do {
            return try TouchPacket.decode(plain)
        } catch {
            throw SessionCryptoError.malformedPacket(error)
        }
    }
}

/// Seals/opens encrypted TCP frame payloads (protocol.md §3.1): `nonce(12) ‖ ciphertext ‖ tag(16)`,
/// ChaCha20-Poly1305 with `tcpKey`, empty AAD, random nonce per frame (DECISIONS P5).
public struct TCPFrameCipher: Sendable {
    private let keyBytes: [UInt8]
    private var key: SymmetricKey { SymmetricKey(data: keyBytes) }

    public init(keys: SessionKeys) { keyBytes = keys.tcpKeyBytes }

    public init(tcpKey: [UInt8]) throws {
        guard tcpKey.count == 32 else { throw SessionCryptoError.badKeyLength }
        keyBytes = tcpKey
    }

    /// Encrypts `plaintext` into a frame body (without the u32be length). `nonce` is random
    /// unless given (tests pass the vector's nonce to check determinism).
    public func seal(_ plaintext: [UInt8], nonce: [UInt8]? = nil) throws -> [UInt8] {
        let n: ChaChaPoly.Nonce
        if let nonce {
            guard nonce.count == 12 else { throw SessionCryptoError.badNonceLength }
            n = try ChaChaPoly.Nonce(data: nonce)
        } else {
            n = ChaChaPoly.Nonce()
        }
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: n)
        return Array(box.combined)
    }

    /// Decrypts a frame body (`nonce ‖ ciphertext ‖ tag`).
    public func open(_ body: [UInt8]) throws -> [UInt8] {
        guard body.count >= 28 else { throw SessionCryptoError.frameTooShort }
        do {
            // Source: https://developer.apple.com/documentation/cryptokit/chachapoly/sealedbox/init(combined:)
            let box = try ChaChaPoly.SealedBox(combined: body)
            return Array(try ChaChaPoly.open(box, using: key))
        } catch {
            throw SessionCryptoError.authenticationFailed
        }
    }
}

/// Cryptographically secure random bytes.
public enum SecureRandom {
    public static func bytes(_ count: Int) -> [UInt8] {
        // SymmetricKey(size:) draws from the system CSPRNG (SecRandomCopyBytes / getrandom).
        var out = [UInt8]()
        out.reserveCapacity(count)
        while out.count < count {
            let k = SymmetricKey(size: .bits256)
            k.withUnsafeBytes { out += $0.prefix(count - out.count) }
        }
        return out
    }
}
