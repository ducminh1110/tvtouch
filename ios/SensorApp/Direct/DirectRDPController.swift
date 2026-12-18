import Foundation
import CoreVideo
import DirectControl
import TVTouchProtocol
import TVInterface
#if canImport(RDPKit)
import RDPKit
#endif

/// Direct control mode: the iPhone itself is an RDP client (RDPKit, pure Swift,
/// github.com/steelbrain/RDPKit); no TVTouch Host is installed on the computer.
///
/// - `RDPSessionClient.run` blocks for the whole session and must run on a dedicated thread,
///   never on a Swift-concurrency executor or NIO loop (RDPKit SessionClient.swift doc comment).
/// - `onCertificate` runs after TLS and before any credential is sent; cancelling there rejects
///   the server (RDPKit SecurityExchange.swift).
/// - Real touch: [MS-RDPEI] over the custom dynamic channel `Microsoft::Windows::RDS::Input`
///   (RDPKit `customDynamicChannels`, `RDPDynamicChannelSession.send`). Falls back to mouse
///   emulation while the server has not opened the channel or suspended touch.
/// - AirPlay mode: graphics frames are decoded with `RDPFrameDecodeQueue` (as RDPKit's
///   Examples/RDPFirstFrameCapture does) and handed to `onFrame` for the TV. Without a TV no
///   frame handler is installed and no picture of the computer is requested or kept.
final class DirectRDPController: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case idle, connecting, connected
        case failed(String)
        case closed
    }

    typealias CertificateApproval = @Sendable (_ sha256: String, _ trustedBySystem: Bool) -> Bool
    /// Decoded picture, its visible width/height (top-left of the buffer) — any thread.
    typealias FrameHandler = @Sendable (CVImageBuffer, Int, Int) -> Void

    private let lock = NSLock()
    #if canImport(RDPKit)
    private var input: RDPInputSession?
    private var cancellation = RDPConnectionCancellation()
    private var touchChannel: RDPDynamicChannelSession?
    #endif
    private var rdpei = RDPEITouchState(desktopWidth: 1920, desktopHeight: 1080)

    let onStatus: @Sendable (Status) -> Void
    let approveCertificate: CertificateApproval
    /// Set before `connect` to receive the remote picture (AirPlay TV mode).
    var onFrame: FrameHandler?
    /// Server touch visuals (CS_READY flag); set before connect.
    var showTouchVisuals = true

    init(onStatus: @escaping @Sendable (Status) -> Void, approveCertificate: @escaping CertificateApproval) {
        self.onStatus = onStatus
        self.approveCertificate = approveCertificate
    }

    /// True while the server accepts real touch input.
    var realTouchActive: Bool { lock.withLock { rdpei.isActive } }

    func connect(target: DirectTarget, password: String) {
        disconnect()
        #if canImport(RDPKit)
        let cancel = RDPConnectionCancellation()
        lock.withLock {
            cancellation = cancel
            rdpei = RDPEITouchState(desktopWidth: target.desktopWidth, desktopHeight: target.desktopHeight)
            rdpei.showTouchVisuals = showTouchVisuals
        }
        let (user, domain) = DirectTarget.splitUser(target.username)
        var cfg = RDPConnectionConfiguration(
            host: target.host,
            port: UInt16(clamping: target.port),
            credentials: RDPCredentials(username: user, domain: domain, password: password),
            timeoutSeconds: 10,
            hideCertificateWarnings: false,
            graphicsFrameCaptureLimit: nil,          // interactive session (as RDPKit's Examples/RDPClient)
            desktopWidth: UInt16(clamping: target.desktopWidth),
            desktopHeight: UInt16(clamping: target.desktopHeight),
            clipboardEnabled: false,
            audioPlaybackEnabled: false,
            clientName: "TVTOUCH",
            customDynamicChannels: [RDPEI.channelName])
        cfg.connectAttempts = 3
        let pinned = target.pinnedCertSHA256
        let approve = approveCertificate
        let status = onStatus
        let frameHandler = onFrame
        let decodeQueue: RDPFrameDecodeQueue? = frameHandler.map { handler in
            RDPFrameDecodeQueue(
                shouldCancel: { cancel.isCancelled },
                onDecoded: { presentation, _, _, _ in
                    handler(presentation.imageBuffer, Int(presentation.frame.width), Int(presentation.frame.height))
                },
                onDecodeFailed: { _, _ in })
        }
        let graphics: RDPGraphicsFrameHandler? = decodeQueue.map { q in
            { frame in
                // A failed decode is skipped; RDPKit asks the server for a keyframe and goes on.
                _ = q.submitAndWait(frame, receivedAt: Date(), shouldContinue: { !cancel.isCancelled })
            }
        }
        let t = Thread { [weak self] in
            status(.connecting)
            let report = RDPSessionClient().run(
                configuration: cfg,
                onGraphicsFrame: graphics,
                onInputReady: { session in
                    self?.lock.withLock { self?.input = session }
                    status(.connected)
                },
                onDynamicChannelOpen: { ch in
                    guard ch.channelName == RDPEI.channelName else { return }
                    self?.lock.withLock { self?.touchChannel = ch }
                },
                onDynamicChannelData: { ch, data in
                    guard ch.channelName == RDPEI.channelName, let self else { return }
                    if let reply = self.lock.withLock({ self.rdpei.receive(data) }) { _ = ch.send(reply) }
                },
                onDynamicChannelClose: { ch in
                    guard ch.channelName == RDPEI.channelName else { return }
                    self?.lock.withLock {
                        self?.touchChannel = nil
                        self?.rdpei = RDPEITouchState(desktopWidth: target.desktopWidth, desktopHeight: target.desktopHeight)
                    }
                },
                onCertificate: { info in
                    let sha = info.sha256 ?? ""
                    if let pinned, !pinned.isEmpty, pinned.caseInsensitiveCompare(sha) == .orderedSame { return }
                    if !approve(sha, info.trusted) { cancel.cancel() }
                },
                cancellation: cancel)
            decodeQueue?.cancel()
            self?.lock.withLock { self?.input = nil; self?.touchChannel = nil }
            if cancel.isCancelled || report.status == "success" { status(.closed) }
            else { status(.failed(report.error ?? report.stage)) }
        }
        t.name = "tvtouch.rdp"
        t.qualityOfService = .userInteractive
        t.start()
        #else
        onStatus(.failed("RDPKit not linked"))
        #endif
    }

    func disconnect() {
        #if canImport(RDPKit)
        let c: RDPConnectionCancellation = lock.withLock {
            let c = cancellation
            input = nil
            touchChannel = nil
            return c
        }
        c.cancel()
        #endif
    }

    /// Real touch frame ([MS-RDPEI]). Returns false when touch is not available (use mouse).
    @discardableResult
    func sendTouch(_ points: [TouchPointRecord], timeUs: UInt64) -> Bool {
        #if canImport(RDPKit)
        let (ch, pdu, active): (RDPDynamicChannelSession?, Data?, Bool) = lock.withLock {
            guard let ch = touchChannel, rdpei.isActive else { return (nil, nil, false) }
            return (ch, rdpei.frame(points, timeUs: timeUs), true)
        }
        if let ch, let pdu { _ = ch.send(pdu) }
        return active
        #else
        return false
        #endif
    }

    func cancelTouches(timeUs: UInt64) {
        #if canImport(RDPKit)
        let (ch, pdu) = lock.withLock { (touchChannel, rdpei.cancelAll(timeUs: timeUs)) }
        if let ch, let pdu { _ = ch.send(pdu) }
        #endif
    }

    /// Mouse/wheel actions from `PointerEmulator`; a no-op while not connected.
    func send(_ actions: [PointerAction]) {
        guard !actions.isEmpty else { return }
        #if canImport(RDPKit)
        guard let session = lock.withLock({ input }) else { return }
        var events: [RDPSlowPathInputEvent] = []
        for a in actions {
            switch a {
            case let .move(x, y):
                events.append(.pointerMove(x: UInt16(clamping: x), y: UInt16(clamping: y)))
            case let .button(b, down, x, y):
                events.append(.pointerButton(button: b == .left ? .left : .right, isDown: down,
                                             x: UInt16(clamping: x), y: UInt16(clamping: y)))
            case let .wheel(v, h, x, y):
                if v != 0 { events.append(.verticalWheel(rotation: v, x: UInt16(clamping: x), y: UInt16(clamping: y))) }
                if h != 0 { events.append(.horizontalWheel(rotation: h, x: UInt16(clamping: x), y: UInt16(clamping: y))) }
            case let .control(down):
                // Left Ctrl, scancode set 1 = 0x1D.
                events.append(.keyboard(scancode: RDPKeyboardScancode(code: 0x1D), isReleased: !down))
            }
        }
        session.send(events)
        #endif
    }

    /// Types text from the TV keyboard (Unicode keyboard events, one UTF-16 unit each,
    /// sent as typed per RDPKit's note on `RDPSlowPathInputEvent.unicode`).
    func sendText(_ text: String) {
        #if canImport(RDPKit)
        guard let session = lock.withLock({ input }) else { return }
        for u in text.utf16 {
            session.send([.unicode(codeUnit: u, isReleased: false), .unicode(codeUnit: u, isReleased: true)])
        }
        #endif
    }

    /// Special keys (scancode set 1: Backspace 0x0E, Enter 0x1C, Tab 0x0F, Esc 0x01).
    func sendKey(_ key: TVRemoteKey) {
        #if canImport(RDPKit)
        guard let session = lock.withLock({ input }) else { return }
        let code: UInt16 = switch key { case .backspace: 0x0E; case .enter: 0x1C; case .tab: 0x0F; case .escape: 0x01 }
        session.send([.keyboard(scancode: RDPKeyboardScancode(code: code), isReleased: false),
                      .keyboard(scancode: RDPKeyboardScancode(code: code), isReleased: true)])
        #endif
    }
}
