// TouchPacket — the UDP touch datagram plaintext, byte-exact per protocol/protocol.md §5.
//
// Layout (little-endian):
//   0  magic u16 = 0x5454 | 2 version u8 = 1 | 3 flags u8 | 4 seq u32 | 8 captureTimeUs u64
//   16 count u8 (0..10) | 17 + 10·i: id u8, state u8, x u16, y u16, confidence u8, hoverMm u8, sizeMm10 u16

/// State of one touch point on the wire (protocol.md §5).
public enum TouchPointState: UInt8, Sendable, Codable, CaseIterable, CustomStringConvertible {
    case hover = 0
    case down = 1
    case move = 2
    case up = 3

    /// Lower-case name used by the test vectors (`stateName`).
    public var description: String {
        switch self {
        case .hover: return "hover"
        case .down: return "down"
        case .move: return "move"
        case .up: return "up"
        }
    }

    /// `true` for `down` and `move`: the finger is in contact.
    public var isContact: Bool { self == .down || self == .move }
}

/// Packet flags (protocol.md §5, byte 3).
public struct TouchPacketFlags: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// bit0: sensor paused — host releases all points and ignores the list.
    public static let paused = TouchPacketFlags(rawValue: 1 << 0)
    /// bit1: sensor is calibrating.
    public static let calibrating = TouchPacketFlags(rawValue: 1 << 1)
    /// bit2: heartbeat (no active points).
    public static let heartbeat = TouchPacketFlags(rawValue: 1 << 2)
}

/// One touch point inside a packet (10 bytes on the wire).
public struct TouchPointRecord: Sendable, Hashable, Codable {
    /// Stable id 0...9, reused when free.
    public var id: UInt8
    public var state: TouchPointState
    /// Normalized x on the selected display, 0...65535 (see `Coordinates`).
    public var x: UInt16
    /// Normalized y on the selected display, 0...65535.
    public var y: UInt16
    /// Confidence 0...255.
    public var confidence: UInt8
    /// Estimated finger-to-screen distance in mm; 255 = unknown.
    public var hoverMm: UInt8
    /// Estimated contact diameter in tenths of a millimetre.
    public var sizeMm10: UInt16

    public static let hoverUnknown: UInt8 = 255

    public init(id: UInt8, state: TouchPointState, x: UInt16, y: UInt16,
                confidence: UInt8, hoverMm: UInt8 = TouchPointRecord.hoverUnknown, sizeMm10: UInt16 = 0) {
        self.id = id
        self.state = state
        self.x = x
        self.y = y
        self.confidence = confidence
        self.hoverMm = hoverMm
        self.sizeMm10 = sizeMm10
    }
}

/// Reasons a plaintext packet is rejected. Raw values match `udp_packets.json` `invalid[].reason`.
public enum TouchPacketError: String, Error, Sendable, Equatable {
    /// Too short, too long, or the point area is not a multiple of 10 bytes.
    case length
    case magic
    case version
    /// `count` does not match the length, or `count > 10`.
    case count
    /// A point id is greater than 9.
    case id
    /// A state byte is greater than 3.
    case state
    /// Two points share the same id.
    case duplicate
}

/// The plaintext touch datagram (before encryption, protocol.md §5).
public struct TouchPacket: Sendable, Hashable {
    public static let magic: UInt16 = 0x5454
    public static let version: UInt8 = 1
    public static let headerSize = 17
    public static let pointSize = 10
    public static let maxPoints = 10
    /// Bytes `[0, 8)` are the AEAD additional data (magic, version, flags, seq).
    public static let aadSize = 8
    /// Largest plaintext: 17 + 10·10 = 117 bytes.
    public static let maxPlaintextSize = headerSize + pointSize * maxPoints

    public var flags: TouchPacketFlags
    public var seq: UInt32
    public var captureTimeUs: UInt64
    public var points: [TouchPointRecord]

    public init(flags: TouchPacketFlags = [], seq: UInt32, captureTimeUs: UInt64, points: [TouchPointRecord] = []) {
        self.flags = flags
        self.seq = seq
        self.captureTimeUs = captureTimeUs
        self.points = points
    }

    /// Encoded size of this packet in bytes.
    public var encodedSize: Int { Self.headerSize + Self.pointSize * points.count }

    /// Encodes the packet. Precondition: at most 10 points (the tracker guarantees this).
    public func encoded() -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(encodedSize)
        encode(into: &out)
        return out
    }

    /// Appends the encoding to `out` (allocation-free when `out` has capacity).
    public func encode(into out: inout [UInt8]) {
        precondition(points.count <= Self.maxPoints, "TouchPacket holds at most 10 points")
        appendLE(Self.magic, to: &out)
        out.append(Self.version)
        out.append(flags.rawValue)
        appendLE(seq, to: &out)
        appendLE(captureTimeUs, to: &out)
        out.append(UInt8(points.count))
        for p in points {
            out.append(p.id)
            out.append(p.state.rawValue)
            appendLE(p.x, to: &out)
            appendLE(p.y, to: &out)
            out.append(p.confidence)
            out.append(p.hoverMm)
            appendLE(p.sizeMm10, to: &out)
        }
    }

    /// Decodes and validates a plaintext packet (receiver rules 1 and 3 of protocol.md §5).
    public static func decode<C: RandomAccessCollection>(_ bytes: C) throws(TouchPacketError) -> TouchPacket
    where C.Element == UInt8, C.Index == Int {
        let n = bytes.count
        // Upper bound: `count` is a u8; anything larger cannot be a well-formed packet.
        guard n >= headerSize, n <= headerSize + pointSize * 255 else { throw .length }
        let b = bytes.startIndex
        let magic = UInt16(bytes[b]) | UInt16(bytes[b + 1]) << 8
        guard magic == Self.magic else { throw .magic }
        guard bytes[b + 2] == Self.version else { throw .version }
        guard (n - headerSize) % pointSize == 0 else { throw .length }
        let flags = TouchPacketFlags(rawValue: bytes[b + 3])
        let seq = readLE(bytes, at: b + 4, as: UInt32.self)
        let capture = readLE(bytes, at: b + 8, as: UInt64.self)
        let count = Int(bytes[b + 16])
        guard count == (n - headerSize) / pointSize, count <= maxPoints else { throw .count }
        var points = [TouchPointRecord]()
        points.reserveCapacity(count)
        var seen: UInt16 = 0
        for i in 0..<count {
            let o = b + headerSize + pointSize * i
            let id = bytes[o]
            guard id <= 9 else { throw .id }
            guard let state = TouchPointState(rawValue: bytes[o + 1]) else { throw .state }
            let bit: UInt16 = 1 << UInt16(id)
            guard seen & bit == 0 else { throw .duplicate }
            seen |= bit
            points.append(TouchPointRecord(
                id: id, state: state,
                x: readLE(bytes, at: o + 2, as: UInt16.self),
                y: readLE(bytes, at: o + 4, as: UInt16.self),
                confidence: bytes[o + 6],
                hoverMm: bytes[o + 7],
                sizeMm10: readLE(bytes, at: o + 8, as: UInt16.self)))
        }
        return TouchPacket(flags: flags, seq: seq, captureTimeUs: capture, points: points)
    }
}

// MARK: - Little-endian helpers

@inline(__always)
func appendLE<T: FixedWidthInteger>(_ value: T, to out: inout [UInt8]) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
}

@inline(__always)
func readLE<C: RandomAccessCollection, T: FixedWidthInteger>(_ bytes: C, at offset: Int, as: T.Type) -> T
where C.Element == UInt8, C.Index == Int {
    var v: T = 0
    for i in 0..<(T.bitWidth / 8) {
        v |= T(truncatingIfNeeded: bytes[offset + i]) << T(i * 8)
    }
    return v
}
