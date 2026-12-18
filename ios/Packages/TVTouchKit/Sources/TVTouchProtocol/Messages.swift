import Foundation

// TCP control messages (protocol.md §3.2 and §4). Every message is a JSON object with `type`,
// `id` (per-sender increasing, from 1) and `ts` (µs, sender's monotonic clock). JSON keys are
// camelCase; unknown keys and unknown `type`s are ignored by the receiver.
//
// `id`/`ts` are optional in the Swift types so that decoding stays lenient (the two plaintext
// handshake messages carry `v` instead); `ControlMessageEncoder` always fills them when sending.

/// Wire names of all message types.
public enum MessageType: String, Sendable, Codable, CaseIterable {
    case sessionInit = "session_init"
    case sessionInitAck = "session_init_ack"
    case keyConfirm = "key_confirm"
    case pairPending = "pair_pending"
    case pairComplete = "pair_complete"
    case hello
    case helloAck = "hello_ack"
    case selectDisplay = "select_display"
    case calibStart = "calib_start"
    case calibShow = "calib_show"
    case calibShown = "calib_shown"
    case calibResult = "calib_result"
    case calibHide = "calib_hide"
    case config
    case state
    case displayChanged = "display_changed"
    case ping
    case pong
    case stats
    case bye
    case error
}

/// Pairing mode announced in `session_init`.
public enum PairingMode: String, Sendable, Codable {
    case known, qr, code
}

/// Common fields of a post-handshake message.
public protocol ControlMessageBody: Codable, Sendable {
    static var messageType: MessageType { get }
    var type: String { get }
    var id: Int? { get set }
    var ts: Int64? { get set }
}

// MARK: - Handshake (plaintext frames)

public struct SessionInit: ControlMessageBody, Equatable {
    public static let messageType = MessageType.sessionInit
    public var type = MessageType.sessionInit.rawValue
    public var id: Int?
    public var ts: Int64?
    public var v: Int
    public var deviceId: String
    public var deviceName: String
    /// b64u of 16 random bytes.
    public var nonce: String
    public var pairing: PairingMode

    public init(v: Int = 1, deviceId: String, deviceName: String, nonce: String, pairing: PairingMode) {
        self.v = v
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.nonce = nonce
        self.pairing = pairing
    }
}

public struct SessionInitAck: ControlMessageBody, Equatable {
    public static let messageType = MessageType.sessionInitAck
    public var type = MessageType.sessionInitAck.rawValue
    public var id: Int?
    public var ts: Int64?
    public var v: Int
    public var hostId: String
    public var hostName: String
    public var nonce: String

    public init(v: Int = 1, hostId: String, hostName: String, nonce: String) {
        self.v = v
        self.hostId = hostId
        self.hostName = hostName
        self.nonce = nonce
    }
}

// MARK: - Session messages

public struct KeyConfirm: ControlMessageBody, Equatable {
    public static let messageType = MessageType.keyConfirm
    public var type = MessageType.keyConfirm.rawValue
    public var id: Int?
    public var ts: Int64?
    /// b64u HMAC-SHA256(confirmKey, transcript(role)).
    public var mac: String
    public init(mac: String) { self.mac = mac }
}

public struct PairPending: ControlMessageBody, Equatable {
    public static let messageType = MessageType.pairPending
    public var type = MessageType.pairPending.rawValue
    public var id: Int?
    public var ts: Int64?
    public var message: String?
    public init(message: String?) { self.message = message }
}

public struct PairComplete: ControlMessageBody, Equatable {
    public static let messageType = MessageType.pairComplete
    public var type = MessageType.pairComplete.rawValue
    public var id: Int?
    public var ts: Int64?
    /// b64u of the new 32-byte pairing secret.
    public var secret: String
    public var hostId: String
    public var hostName: String
    public init(secret: String, hostId: String, hostName: String) {
        self.secret = secret
        self.hostId = hostId
        self.hostName = hostName
    }
}

public struct Capabilities: Codable, Sendable, Equatable {
    public var lidar: Bool
    public var maxFps: Int
    public var maxTouches: Int
    public init(lidar: Bool, maxFps: Int, maxTouches: Int) {
        self.lidar = lidar
        self.maxFps = maxFps
        self.maxTouches = maxTouches
    }
}

public struct Hello: ControlMessageBody, Equatable {
    public static let messageType = MessageType.hello
    public var type = MessageType.hello.rawValue
    public var id: Int?
    public var ts: Int64?
    public var protocolVersion: Int
    public var model: String
    public var appVersion: String
    public var deviceName: String
    public var capabilities: Capabilities

    enum CodingKeys: String, CodingKey {
        case type, id, ts, model, appVersion, deviceName, capabilities
        case protocolVersion = "protocol"
    }

    public init(protocolVersion: Int = 1, model: String, appVersion: String, deviceName: String, capabilities: Capabilities) {
        self.protocolVersion = protocolVersion
        self.model = model
        self.appVersion = appVersion
        self.deviceName = deviceName
        self.capabilities = capabilities
    }
}

/// One display of the Host (`hello_ack.displays[]`). `x, y, widthPx, heightPx` are physical
/// pixels on the virtual desktop; `widthMm/heightMm` are 0 when unknown.
public struct DisplayInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var widthPx: Int
    public var heightPx: Int
    public var widthMm: Double
    public var heightMm: Double
    public var scale: Double
    public var isPrimary: Bool
    public var x: Int
    public var y: Int

    public init(id: String, name: String, widthPx: Int, heightPx: Int, widthMm: Double = 0, heightMm: Double = 0,
                scale: Double = 1, isPrimary: Bool = false, x: Int = 0, y: Int = 0) {
        self.id = id
        self.name = name
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.widthMm = widthMm
        self.heightMm = heightMm
        self.scale = scale
        self.isPrimary = isPrimary
        self.x = x
        self.y = y
    }

    /// Diagonal in inches derived from EDID millimetres, or `nil` when unknown.
    public var edidDiagonalInch: Double? {
        guard widthMm > 0, heightMm > 0 else { return nil }
        return (widthMm * widthMm + heightMm * heightMm).squareRoot() / 25.4
    }
}

public struct HostFeatures: Codable, Sendable, Equatable {
    public var multiTouch: Bool
    public var gestures: Bool
    /// `"touch"` or `"mouse"`.
    public var inputMode: String
    public init(multiTouch: Bool, gestures: Bool, inputMode: String) {
        self.multiTouch = multiTouch
        self.gestures = gestures
        self.inputMode = inputMode
    }
}

public struct HelloAck: ControlMessageBody, Equatable {
    public static let messageType = MessageType.helloAck
    public var type = MessageType.helloAck.rawValue
    public var id: Int?
    public var ts: Int64?
    public var hostVersion: String
    public var os: String
    public var osVersion: String
    public var displays: [DisplayInfo]
    public var features: HostFeatures
    public var udpPort: Int
    public var selectedDisplayId: String?
    public var diagonalInch: Double?

    public init(hostVersion: String, os: String, osVersion: String, displays: [DisplayInfo], features: HostFeatures,
                udpPort: Int, selectedDisplayId: String?, diagonalInch: Double?) {
        self.hostVersion = hostVersion
        self.os = os
        self.osVersion = osVersion
        self.displays = displays
        self.features = features
        self.udpPort = udpPort
        self.selectedDisplayId = selectedDisplayId
        self.diagonalInch = diagonalInch
    }
}

public struct SelectDisplay: ControlMessageBody, Equatable {
    public static let messageType = MessageType.selectDisplay
    public var type = MessageType.selectDisplay.rawValue
    public var id: Int?
    public var ts: Int64?
    public var displayId: String
    public var diagonalInch: Double?
    public init(displayId: String, diagonalInch: Double?) {
        self.displayId = displayId
        self.diagonalInch = diagonalInch
    }
}

/// `calib_start.mode`.
public enum CalibrationMode: String, Sendable, Codable {
    case full, quick, frame
}

public struct CalibStart: ControlMessageBody, Equatable {
    public static let messageType = MessageType.calibStart
    public var type = MessageType.calibStart.rawValue
    public var id: Int?
    public var ts: Int64?
    public var mode: CalibrationMode
    public init(mode: CalibrationMode) { self.mode = mode }
}

/// `calib_show.pattern`.
public enum CalibPattern: String, Sendable, Codable {
    case black, qr, frame, dots, crosses, target
}

/// A normalized point (0..1) on the selected display.
public struct NormalizedPoint: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct CalibShow: ControlMessageBody, Equatable {
    public static let messageType = MessageType.calibShow
    public var type = MessageType.calibShow.rawValue
    public var id: Int?
    public var ts: Int64?
    public var pattern: CalibPattern
    public var round: Int?
    public var on: Bool?
    /// 8 hex chars of the calibration run (also embedded in the QR payloads).
    public var nonce: String
    public var points: [NormalizedPoint]?
    /// Fraction of the display width (default 0.02).
    public var dotDiameter: Double?
    /// Fraction of the display height (default 0.12).
    public var qrSize: Double?

    public init(pattern: CalibPattern, round: Int? = nil, on: Bool? = nil, nonce: String,
                points: [NormalizedPoint]? = nil, dotDiameter: Double? = nil, qrSize: Double? = nil) {
        self.pattern = pattern
        self.round = round
        self.on = on
        self.nonce = nonce
        self.points = points
        self.dotDiameter = dotDiameter
        self.qrSize = qrSize
    }
}

public struct CalibShown: ControlMessageBody, Equatable {
    public static let messageType = MessageType.calibShown
    public var type = MessageType.calibShown.rawValue
    public var id: Int?
    public var ts: Int64?
    /// `id` of the `calib_show` this answers.
    public var requestId: Int
    /// Host-clock µs at which the frame was on screen.
    public var shownAt: Int64
    public var pattern: CalibPattern?
    public var widthPx: Int
    public var heightPx: Int

    public init(requestId: Int, shownAt: Int64, pattern: CalibPattern?, widthPx: Int, heightPx: Int) {
        self.requestId = requestId
        self.shownAt = shownAt
        self.pattern = pattern
        self.widthPx = widthPx
        self.heightPx = heightPx
    }
}

/// `calib_result.reason`.
public enum CalibFailureReason: String, Sendable, Codable, CaseIterable {
    case lowLight = "low_light"
    case occluded
    case outOfFrame = "out_of_frame"
    case blurry
    case tooClose = "too_close"
    case other
}

public struct CalibResult: ControlMessageBody, Equatable {
    public static let messageType = MessageType.calibResult
    public var type = MessageType.calibResult.rawValue
    public var id: Int?
    public var ts: Int64?
    public var ok: Bool
    public var rmsPx: Double
    public var dotsFound: Int
    public var dotsTotal: Int
    public var reason: CalibFailureReason?
    public var message: String?

    public init(ok: Bool, rmsPx: Double, dotsFound: Int, dotsTotal: Int, reason: CalibFailureReason?, message: String?) {
        self.ok = ok
        self.rmsPx = rmsPx
        self.dotsFound = dotsFound
        self.dotsTotal = dotsTotal
        self.reason = reason
        self.message = message
    }

    // `reason` and `message` are written as explicit `null` when absent (protocol.md: "null hoặc …").
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(ts, forKey: .ts)
        try c.encode(ok, forKey: .ok)
        try c.encode(rmsPx, forKey: .rmsPx)
        try c.encode(dotsFound, forKey: .dotsFound)
        try c.encode(dotsTotal, forKey: .dotsTotal)
        try c.encode(reason, forKey: .reason)
        try c.encode(message, forKey: .message)
    }

    enum CodingKeys: String, CodingKey {
        case type, id, ts, ok, rmsPx, dotsFound, dotsTotal, reason, message
    }
}

public struct CalibHide: ControlMessageBody, Equatable {
    public static let messageType = MessageType.calibHide
    public var type = MessageType.calibHide.rawValue
    public var id: Int?
    public var ts: Int64?
    public init() {}
}

/// `config`: a partial or full `TouchConfig` (absent keys keep their value).
public struct ConfigMessage: ControlMessageBody, Equatable {
    public static let messageType = MessageType.config
    public var type = MessageType.config.rawValue
    public var id: Int?
    public var ts: Int64?
    public var touch: [String: JSONValue]
    public init(touch: [String: JSONValue]) { self.touch = touch }
    public init(full config: TouchConfig) { self.touch = config.jsonObject() }
}

/// `state.state`.
public enum SensorRunState: String, Sendable, Codable, CaseIterable {
    case running, paused, calibrating, framing, recalibrating, stopped
}

public struct StateMessage: ControlMessageBody, Equatable {
    public static let messageType = MessageType.state
    public var type = MessageType.state.rawValue
    public var id: Int?
    public var ts: Int64?
    public var state: SensorRunState
    public var reason: String?
    public init(state: SensorRunState, reason: String?) {
        self.state = state
        self.reason = reason
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(ts, forKey: .ts)
        try c.encode(state, forKey: .state)
        try c.encode(reason, forKey: .reason)
    }

    enum CodingKeys: String, CodingKey { case type, id, ts, state, reason }
}

public struct DisplayChanged: ControlMessageBody, Equatable {
    public static let messageType = MessageType.displayChanged
    public var type = MessageType.displayChanged.rawValue
    public var id: Int?
    public var ts: Int64?
    public var displayId: String
    public var widthPx: Int
    public var heightPx: Int
    public var needsRecalibration: Bool
    public init(displayId: String, widthPx: Int, heightPx: Int, needsRecalibration: Bool) {
        self.displayId = displayId
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.needsRecalibration = needsRecalibration
    }
}

public struct Ping: ControlMessageBody, Equatable {
    public static let messageType = MessageType.ping
    public var type = MessageType.ping.rawValue
    public var id: Int?
    public var ts: Int64?
    public var t1: Int64
    public init(t1: Int64) { self.t1 = t1 }
}

public struct Pong: ControlMessageBody, Equatable {
    public static let messageType = MessageType.pong
    public var type = MessageType.pong.rawValue
    public var id: Int?
    public var ts: Int64?
    public var t1: Int64
    public var t2: Int64
    public var t3: Int64
    public init(t1: Int64, t2: Int64, t3: Int64) {
        self.t1 = t1
        self.t2 = t2
        self.t3 = t3
    }
}

/// Thermal state names used in `stats.thermal`.
public enum ThermalLevel: String, Sendable, Codable, CaseIterable, Comparable {
    case nominal, fair, serious, critical

    private var rank: Int {
        switch self {
        case .nominal: return 0
        case .fair: return 1
        case .serious: return 2
        case .critical: return 3
        }
    }

    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rank < b.rank }
}

public struct StatsMessage: ControlMessageBody, Equatable {
    public static let messageType = MessageType.stats
    public var type = MessageType.stats.rawValue
    public var id: Int?
    public var ts: Int64?
    public var fps: Double
    public var procMs: Double
    public var thermal: ThermalLevel
    /// 0...1, or -1 when unknown.
    public var battery: Double
    public var charging: Bool
    public var packetsSent: Int
    public var droppedFrames: Int

    public init(fps: Double, procMs: Double, thermal: ThermalLevel, battery: Double, charging: Bool,
                packetsSent: Int, droppedFrames: Int) {
        self.fps = fps
        self.procMs = procMs
        self.thermal = thermal
        self.battery = battery
        self.charging = charging
        self.packetsSent = packetsSent
        self.droppedFrames = droppedFrames
    }
}

public struct Bye: ControlMessageBody, Equatable {
    public static let messageType = MessageType.bye
    public var type = MessageType.bye.rawValue
    public var id: Int?
    public var ts: Int64?
    public var reason: String?
    public init(reason: String?) { self.reason = reason }
}

/// `error.code` values defined by protocol.md (others are passed through as strings).
public struct ErrorMessage: ControlMessageBody, Equatable {
    public static let messageType = MessageType.error
    public static let unknownDevice = "unknown_device"
    public static let rateLimited = "rate_limited"
    public static let noPairingOffer = "no_pairing_offer"
    public static let version = "version"

    public var type = MessageType.error.rawValue
    public var id: Int?
    public var ts: Int64?
    public var code: String
    public var message: String?
    public init(code: String, message: String?) {
        self.code = code
        self.message = message
    }
}

// MARK: - Decoding

/// A decoded control message.
public enum ControlMessage: Sendable, Equatable {
    case sessionInit(SessionInit)
    case sessionInitAck(SessionInitAck)
    case keyConfirm(KeyConfirm)
    case pairPending(PairPending)
    case pairComplete(PairComplete)
    case hello(Hello)
    case helloAck(HelloAck)
    case selectDisplay(SelectDisplay)
    case calibStart(CalibStart)
    case calibShow(CalibShow)
    case calibShown(CalibShown)
    case calibResult(CalibResult)
    case calibHide(CalibHide)
    case config(ConfigMessage)
    case state(StateMessage)
    case displayChanged(DisplayChanged)
    case ping(Ping)
    case pong(Pong)
    case stats(StatsMessage)
    case bye(Bye)
    case error(ErrorMessage)
    /// A message with a `type` this build does not know (ignored, logged).
    case unknown(type: String)

    private struct Header: Decodable { var type: String }

    /// Decodes one JSON message. Throws only when the JSON is malformed or a *known* type
    /// lacks a required field.
    public static func decode(_ data: Data) throws -> ControlMessage {
        let dec = JSONDecoder()
        let header = try dec.decode(Header.self, from: data)
        guard let t = MessageType(rawValue: header.type) else { return .unknown(type: header.type) }
        switch t {
        case .sessionInit: return .sessionInit(try dec.decode(SessionInit.self, from: data))
        case .sessionInitAck: return .sessionInitAck(try dec.decode(SessionInitAck.self, from: data))
        case .keyConfirm: return .keyConfirm(try dec.decode(KeyConfirm.self, from: data))
        case .pairPending: return .pairPending(try dec.decode(PairPending.self, from: data))
        case .pairComplete: return .pairComplete(try dec.decode(PairComplete.self, from: data))
        case .hello: return .hello(try dec.decode(Hello.self, from: data))
        case .helloAck: return .helloAck(try dec.decode(HelloAck.self, from: data))
        case .selectDisplay: return .selectDisplay(try dec.decode(SelectDisplay.self, from: data))
        case .calibStart: return .calibStart(try dec.decode(CalibStart.self, from: data))
        case .calibShow: return .calibShow(try dec.decode(CalibShow.self, from: data))
        case .calibShown: return .calibShown(try dec.decode(CalibShown.self, from: data))
        case .calibResult: return .calibResult(try dec.decode(CalibResult.self, from: data))
        case .calibHide: return .calibHide(try dec.decode(CalibHide.self, from: data))
        case .config: return .config(try dec.decode(ConfigMessage.self, from: data))
        case .state: return .state(try dec.decode(StateMessage.self, from: data))
        case .displayChanged: return .displayChanged(try dec.decode(DisplayChanged.self, from: data))
        case .ping: return .ping(try dec.decode(Ping.self, from: data))
        case .pong: return .pong(try dec.decode(Pong.self, from: data))
        case .stats: return .stats(try dec.decode(StatsMessage.self, from: data))
        case .bye: return .bye(try dec.decode(Bye.self, from: data))
        case .error: return .error(try dec.decode(ErrorMessage.self, from: data))
        }
    }

    /// The `type` string of this message.
    public var typeName: String {
        switch self {
        case .unknown(let t): return t
        case .sessionInit: return MessageType.sessionInit.rawValue
        case .sessionInitAck: return MessageType.sessionInitAck.rawValue
        case .keyConfirm: return MessageType.keyConfirm.rawValue
        case .pairPending: return MessageType.pairPending.rawValue
        case .pairComplete: return MessageType.pairComplete.rawValue
        case .hello: return MessageType.hello.rawValue
        case .helloAck: return MessageType.helloAck.rawValue
        case .selectDisplay: return MessageType.selectDisplay.rawValue
        case .calibStart: return MessageType.calibStart.rawValue
        case .calibShow: return MessageType.calibShow.rawValue
        case .calibShown: return MessageType.calibShown.rawValue
        case .calibResult: return MessageType.calibResult.rawValue
        case .calibHide: return MessageType.calibHide.rawValue
        case .config: return MessageType.config.rawValue
        case .state: return MessageType.state.rawValue
        case .displayChanged: return MessageType.displayChanged.rawValue
        case .ping: return MessageType.ping.rawValue
        case .pong: return MessageType.pong.rawValue
        case .stats: return MessageType.stats.rawValue
        case .bye: return MessageType.bye.rawValue
        case .error: return MessageType.error.rawValue
        }
    }
}

/// Stamps `id` (increasing from 1) and `ts` on outgoing messages and encodes them as JSON.
public struct ControlMessageEncoder: Sendable {
    private var nextId: Int = 1
    private let clock: any MonotonicClock

    public init(clock: any MonotonicClock = SystemMonotonicClock()) { self.clock = clock }

    /// The id the next message will get.
    public var peekNextId: Int { nextId }

    /// Assigns id/ts and encodes. Returns the JSON bytes and the id used.
    public mutating func encode<M: ControlMessageBody>(_ message: M) throws -> (data: Data, id: Int) {
        var m = message
        let id = nextId
        nextId += 1
        m.id = id
        m.ts = Int64(clamping: clock.nowUs())
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try enc.encode(m), id)
    }

    /// Encodes a plaintext handshake message (no id/ts).
    public static func encodeHandshake<M: ControlMessageBody>(_ message: M) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(message)
    }
}
