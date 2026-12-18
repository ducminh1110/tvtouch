import Foundation
import TVTouchProtocol

/// [MS-RDPEI] Remote Desktop Protocol: Input Virtual Channel Extension — real multi-touch over RDP.
///
/// The server opens the dynamic virtual channel `Microsoft::Windows::RDS::Input`, sends
/// RDPINPUT_SC_READY_PDU; the client answers RDPINPUT_CS_READY_PDU and then sends
/// RDPINPUT_TOUCH_EVENT_PDUs. Encodings mirror FreeRDP's interoperable implementation
/// (channels/rdpei/rdpei_common.c, client/rdpei_main.c) and the [MS-RDPEI] sections cited below.
public enum RDPEI {
    public static let channelName = "Microsoft::Windows::RDS::Input"

    // 2.2.2.1 RDPINPUT_HEADER eventId
    public static let eventSCReady: UInt16 = 0x0001
    public static let eventCSReady: UInt16 = 0x0002
    public static let eventTouch: UInt16 = 0x0003
    public static let eventSuspendTouch: UInt16 = 0x0004
    public static let eventResumeTouch: UInt16 = 0x0005
    public static let eventDismissHoveringContact: UInt16 = 0x0006
    public static let headerLength = 6

    public static let protocolV100: UInt32 = 0x0001_0000
    public static let protocolV101: UInt32 = 0x0001_0001
    public static let protocolV200: UInt32 = 0x0002_0000
    public static let protocolV300: UInt32 = 0x0003_0000

    // 2.2.3.2 RDPINPUT_CS_READY_PDU flags
    public static let csReadyShowTouchVisuals: UInt32 = 0x1
    public static let csReadyDisableTimestampInjection: UInt32 = 0x2

    // 2.2.3.3.1.1 RDPINPUT_CONTACT_DATA
    public static let fieldContactRect: UInt16 = 0x0001
    public static let fieldOrientation: UInt16 = 0x0002
    public static let fieldPressure: UInt16 = 0x0004

    public struct ContactFlags: OptionSet, Sendable, Hashable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let down = ContactFlags(rawValue: 0x01)
        public static let update = ContactFlags(rawValue: 0x02)
        public static let up = ContactFlags(rawValue: 0x04)
        public static let inRange = ContactFlags(rawValue: 0x08)
        public static let inContact = ContactFlags(rawValue: 0x10)
        public static let canceled = ContactFlags(rawValue: 0x20)
    }

    public struct Contact: Sendable, Equatable {
        public var id: UInt8
        public var x: Int32
        public var y: Int32
        public var flags: ContactFlags
        /// Half-size of the contact rectangle in desktop pixels.
        public var radius: Int16
        /// 0...1024 ([MS-RDPEI] pressure is normalized to 1024).
        public var pressure: UInt32?
        public init(id: UInt8, x: Int32, y: Int32, flags: ContactFlags, radius: Int16 = 2, pressure: UInt32? = nil) {
            self.id = id; self.x = x; self.y = y; self.flags = flags; self.radius = radius; self.pressure = pressure
        }
    }

    public enum EncodeError: Error { case outOfRange }

    // MARK: Variable-length integers (2.2.2.x)

    /// TWO_BYTE_UNSIGNED_INTEGER (max 0x7FFF).
    public static func put2U(_ v: UInt16, _ out: inout [UInt8]) throws {
        guard v <= 0x7FFF else { throw EncodeError.outOfRange }
        if v >= 0x7F { out += [UInt8(0x80 | (v >> 8)), UInt8(v & 0xFF)] } else { out.append(UInt8(v)) }
    }

    /// TWO_BYTE_SIGNED_INTEGER (magnitude max 0x3FFF, bit 6 of the first byte = negative).
    public static func put2S(_ v: Int16, _ out: inout [UInt8]) throws {
        let neg = v < 0
        let m = Int(v).magnitude
        guard m <= 0x3FFF else { throw EncodeError.outOfRange }
        let sign: UInt8 = neg ? 0x40 : 0
        if m >= 0x3F { out += [0x80 | sign | UInt8(m >> 8), UInt8(m & 0xFF)] } else { out.append(sign | UInt8(m)) }
    }

    /// FOUR_BYTE_UNSIGNED_INTEGER (top 2 bits = extra byte count, max 0x3FFFFFFF).
    public static func put4U(_ v: UInt32, _ out: inout [UInt8]) throws {
        switch v {
        case 0...0x3F: out.append(UInt8(v))
        case 0...0x3FFF: out += [0x40 | UInt8(v >> 8), UInt8(v & 0xFF)]
        case 0...0x3F_FFFF: out += [0x80 | UInt8(v >> 16), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        case 0...0x3FFF_FFFF: out += [0xC0 | UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        default: throw EncodeError.outOfRange
        }
    }

    /// FOUR_BYTE_SIGNED_INTEGER (2 bits count, 1 bit sign, magnitude max 0x1FFFFFFF).
    public static func put4S(_ v: Int32, _ out: inout [UInt8]) throws {
        let s: UInt8 = v < 0 ? 0x20 : 0
        let m = UInt32(Int64(v).magnitude)
        switch m {
        case 0...0x1F: out.append(s | UInt8(m))
        case 0...0x1FFF: out += [0x40 | s | UInt8(m >> 8), UInt8(m & 0xFF)]
        case 0...0x1F_FFFF: out += [0x80 | s | UInt8(m >> 16), UInt8((m >> 8) & 0xFF), UInt8(m & 0xFF)]
        case 0...0x1FFF_FFFF: out += [0xC0 | s | UInt8(m >> 24), UInt8((m >> 16) & 0xFF), UInt8((m >> 8) & 0xFF), UInt8(m & 0xFF)]
        default: throw EncodeError.outOfRange
        }
    }

    /// EIGHT_BYTE_UNSIGNED_INTEGER (top 3 bits = extra byte count, max 0x1FFFFFFFFFFFFFFF).
    public static func put8U(_ v: UInt64, _ out: inout [UInt8]) throws {
        guard v <= 0x1FFF_FFFF_FFFF_FFFF else { throw EncodeError.outOfRange }
        var extra = 0
        while extra < 7 && v > (UInt64(0x1F) << (8 * UInt64(extra))) | ((UInt64(1) << (8 * UInt64(extra))) - 1) { extra += 1 }
        out.append(UInt8(extra << 5) | UInt8((v >> (8 * UInt64(extra))) & 0x1F))
        for i in stride(from: extra - 1, through: 0, by: -1) { out.append(UInt8((v >> (8 * UInt64(i))) & 0xFF)) }
    }

    // MARK: PDUs

    private static func pdu(_ eventId: UInt16, _ body: [UInt8]) -> Data {
        let len = UInt32(headerLength + body.count)
        var d = Data([UInt8(eventId & 0xFF), UInt8(eventId >> 8),
                      UInt8(len & 0xFF), UInt8((len >> 8) & 0xFF), UInt8((len >> 16) & 0xFF), UInt8(len >> 24)])
        d.append(contentsOf: body)
        return d
    }

    private static func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }

    /// 2.2.3.2 RDPINPUT_CS_READY_PDU.
    public static func csReady(flags: UInt32, version: UInt32, maxContacts: UInt16) -> Data {
        pdu(eventCSReady, le32(flags) + le32(version) + [UInt8(maxContacts & 0xFF), UInt8(maxContacts >> 8)])
    }

    /// 2.2.3.3 RDPINPUT_TOUCH_EVENT_PDU with one RDPINPUT_TOUCH_FRAME.
    /// - Parameter frameOffsetUs: µs since the previous frame (0 for the first one).
    public static func touchEvent(contacts: [Contact], frameOffsetUs: UInt64, encodeTimeMs: UInt32 = 0) throws -> Data {
        var b: [UInt8] = []
        try put4U(encodeTimeMs, &b)
        try put2U(1, &b)                       // frameCount
        try put2U(UInt16(contacts.count), &b)  // contactCount
        try put8U(frameOffsetUs, &b)
        for c in contacts {
            b.append(c.id)
            var fields = fieldContactRect
            if c.pressure != nil { fields |= fieldPressure }
            try put2U(fields, &b)
            try put4S(c.x, &b)
            try put4S(c.y, &b)
            try put4U(c.flags.rawValue, &b)
            let clamp: (Int32) -> Int16 = { Int16(clamping: max(-0x3FFF, min(0x3FFF, $0))) }
            try put2S(clamp(c.x - Int32(c.radius)), &b)
            try put2S(clamp(c.y - Int32(c.radius)), &b)
            try put2S(clamp(c.x + Int32(c.radius)), &b)
            try put2S(clamp(c.y + Int32(c.radius)), &b)
            if let p = c.pressure { try put4U(min(p, 1024), &b) }
        }
        return pdu(eventTouch, b)
    }

    /// Parsed server → client PDU.
    public enum ServerPDU: Equatable, Sendable {
        case ready(version: UInt32, features: UInt32)
        case suspend
        case resume
        case dismissHover(contactId: UInt8)
        case other(eventId: UInt16)
    }

    public static func parse(_ d: Data) -> ServerPDU? {
        let b = [UInt8](d)
        guard b.count >= headerLength else { return nil }
        let eventId = UInt16(b[0]) | UInt16(b[1]) << 8
        let u32: (Int) -> UInt32? = { i in
            i + 4 <= b.count ? UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24 : nil
        }
        switch eventId {
        case eventSCReady:
            guard let v = u32(6) else { return nil }
            return .ready(version: v, features: u32(10) ?? 0)
        case eventSuspendTouch: return .suspend
        case eventResumeTouch: return .resume
        case eventDismissHoveringContact: return .dismissHover(contactId: b.count > 6 ? b[6] : 0)
        default: return .other(eventId: eventId)
        }
    }
}

/// Client-side RDPEI state: negotiates on SC_READY and turns TVTouch touch frames
/// (full state, ids 0...9, normalized 0...65535) into valid contact transitions
/// ([MS-RDPEI] 3.1.1.1 Touch Contact State Transitions).
public struct RDPEITouchState: Sendable {
    public private(set) var ready = false
    public private(set) var suspended = false
    public private(set) var version: UInt32 = RDPEI.protocolV200
    public var desktopWidth: Int
    public var desktopHeight: Int
    /// Ask the server to draw its own touch feedback (helps on a TV far from the user).
    public var showTouchVisuals = true

    private enum Contact: Sendable { case hovering(Int32, Int32), touching(Int32, Int32) }
    private var contacts: [UInt8: Contact] = [:]
    private var lastFrameUs: UInt64?

    public init(desktopWidth: Int, desktopHeight: Int) {
        self.desktopWidth = max(1, desktopWidth)
        self.desktopHeight = max(1, desktopHeight)
    }

    /// Handles a server PDU; returns data to send back (CS_READY), if any.
    public mutating func receive(_ data: Data) -> Data? {
        switch RDPEI.parse(data) {
        case let .ready(v, _)?:
            version = min(v, RDPEI.protocolV200)
            ready = true
            suspended = false
            var flags: UInt32 = showTouchVisuals ? RDPEI.csReadyShowTouchVisuals : 0
            if version > RDPEI.protocolV100 { flags |= RDPEI.csReadyDisableTimestampInjection }
            return RDPEI.csReady(flags: flags, version: version, maxContacts: 10)
        case .suspend?: suspended = true
        case .resume?: suspended = false
        case let .dismissHover(id)?:
            if case .hovering = contacts[id] { contacts[id] = nil }
        default: break
        }
        return nil
    }

    public var isActive: Bool { ready && !suspended }

    /// Converts one full-state frame into a touch event PDU (nil when nothing changed).
    public mutating func frame(_ points: [TouchPointRecord], timeUs: UInt64) -> Data? {
        guard isActive else { return nil }
        var out: [RDPEI.Contact] = []
        var seen = Set<UInt8>()
        for p in points {
            seen.insert(p.id)
            let x = Int32((Double(p.x) / 65535 * Double(desktopWidth - 1)).rounded())
            let y = Int32((Double(p.y) / 65535 * Double(desktopHeight - 1)).rounded())
            let r = Int16(clamping: max(2, Int(p.sizeMm10) / 20))
            switch (p.state, contacts[p.id]) {
            case (.down, .touching?), (.move, .touching?):
                out.append(.init(id: p.id, x: x, y: y, flags: [.update, .inRange, .inContact], radius: r, pressure: 512))
                contacts[p.id] = .touching(x, y)
            case (.down, _), (.move, _):
                out.append(.init(id: p.id, x: x, y: y, flags: [.down, .inRange, .inContact], radius: r, pressure: 512))
                contacts[p.id] = .touching(x, y)
            case (.up, .touching?):
                out.append(.init(id: p.id, x: x, y: y, flags: [.up], radius: r))
                contacts[p.id] = nil
            case (.up, .hovering?):
                out.append(.init(id: p.id, x: x, y: y, flags: [.update, .canceled], radius: r))
                contacts[p.id] = nil
            case (.up, nil):
                break
            case (.hover, .touching?):
                // Lifted but still near the screen: UP|INRANGE, then hover updates.
                out.append(.init(id: p.id, x: x, y: y, flags: [.up, .inRange], radius: r))
                contacts[p.id] = .hovering(x, y)
            case (.hover, _):
                out.append(.init(id: p.id, x: x, y: y, flags: [.update, .inRange], radius: r))
                contacts[p.id] = .hovering(x, y)
            }
        }
        // Contacts missing from a full-state frame are gone: release them.
        for (id, c) in contacts where !seen.contains(id) {
            switch c {
            case let .touching(x, y): out.append(.init(id: id, x: x, y: y, flags: [.up]))
            case let .hovering(x, y): out.append(.init(id: id, x: x, y: y, flags: [.update, .canceled]))
            }
            contacts[id] = nil
        }
        guard !out.isEmpty else { return nil }
        let offset = lastFrameUs.map { timeUs >= $0 ? timeUs - $0 : 0 } ?? 0
        lastFrameUs = timeUs
        return try? RDPEI.touchEvent(contacts: out.sorted { $0.id < $1.id }, frameOffsetUs: offset)
    }

    /// Cancels every contact (pause, disconnect, app to background).
    public mutating func cancelAll(timeUs: UInt64) -> Data? {
        guard isActive, !contacts.isEmpty else { contacts = [:]; return nil }
        let out = contacts.map { id, c -> RDPEI.Contact in
            switch c {
            case let .touching(x, y): return .init(id: id, x: x, y: y, flags: [.up, .canceled])
            case let .hovering(x, y): return .init(id: id, x: x, y: y, flags: [.update, .canceled])
            }
        }
        contacts = [:]
        let offset = lastFrameUs.map { timeUs >= $0 ? timeUs - $0 : 0 } ?? 0
        lastFrameUs = timeUs
        return try? RDPEI.touchEvent(contacts: out.sorted { $0.id < $1.id }, frameOffsetUs: offset)
    }
}
