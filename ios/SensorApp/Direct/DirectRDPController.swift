import Foundation
import DirectControl
#if canImport(RDPKit)
import RDPKit
#endif

/// Direct control mode: the iPhone itself is an RDP client (RDPKit, pure Swift,
/// github.com/steelbrain/RDPKit) and sends mouse/wheel input; no TVTouch Host is installed.
///
/// RDPKit's `RDPSessionClient.run` blocks for the whole session and must run on a dedicated
/// thread, never on a Swift-concurrency executor or NIO loop (RDPKit SessionClient.swift doc
/// comment). Input goes through the `RDPInputSession` handed to `onInputReady`.
/// `onCertificate` runs after TLS and before any credential is sent; cancelling there rejects
/// the server (RDPKit SecurityExchange.swift).
///
/// No screen image is requested or kept: `onGraphicsFrame` is nil (spec §7.3 privacy).
final class DirectRDPController: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case idle, connecting, connected
        case failed(String)
        case closed
    }

    /// Asked on the connection thread when the certificate is not the pinned one.
    /// Return true to accept (the app then pins the new SHA-256).
    typealias CertificateApproval = @Sendable (_ sha256: String, _ trustedBySystem: Bool) -> Bool

    private let lock = NSLock()
    private var thread: Thread?
    #if canImport(RDPKit)
    private var input: RDPInputSession?
    private var cancellation = RDPConnectionCancellation()
    #endif
    private var ctrlDown = false

    let onStatus: @Sendable (Status) -> Void
    let approveCertificate: CertificateApproval

    init(onStatus: @escaping @Sendable (Status) -> Void, approveCertificate: @escaping CertificateApproval) {
        self.onStatus = onStatus
        self.approveCertificate = approveCertificate
    }

    var isAvailable: Bool {
        #if canImport(RDPKit)
        true
        #else
        false
        #endif
    }

    func connect(target: DirectTarget, password: String) {
        disconnect()
        #if canImport(RDPKit)
        let cancel = RDPConnectionCancellation()
        lock.withLock { cancellation = cancel }
        let (user, domain) = DirectTarget.splitUser(target.username)
        var cfg = RDPConnectionConfiguration(
            host: target.host,
            port: UInt16(clamping: target.port),
            credentials: RDPCredentials(username: user, domain: domain, password: password),
            timeoutSeconds: 10,
            hideCertificateWarnings: false,
            graphicsFrameCaptureLimit: nil,          // interactive session: no frame cap
            desktopWidth: UInt16(clamping: target.desktopWidth),
            desktopHeight: UInt16(clamping: target.desktopHeight),
            clipboardEnabled: false,
            audioPlaybackEnabled: false,
            clientName: "TVTOUCH")
        cfg.connectAttempts = 3
        let pinned = target.pinnedCertSHA256
        let approve = approveCertificate
        let status = onStatus
        let t = Thread { [weak self] in
            status(.connecting)
            let report = RDPSessionClient().run(
                configuration: cfg,
                onInputReady: { session in
                    self?.lock.withLock { self?.input = session }
                    status(.connected)
                },
                onCertificate: { info in
                    let sha = info.sha256 ?? ""
                    if let pinned, !pinned.isEmpty, pinned.caseInsensitiveCompare(sha) == .orderedSame { return }
                    if !approve(sha, info.trusted) { cancel.cancel() }
                },
                cancellation: cancel)
            self?.lock.withLock { self?.input = nil }
            if cancel.isCancelled { status(.closed) }
            else if report.status == "success" { status(.closed) }
            else { status(.failed(report.error ?? report.stage)) }
        }
        t.name = "tvtouch.rdp"
        t.qualityOfService = .userInteractive
        lock.withLock { thread = t }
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
            thread = nil
            return c
        }
        c.cancel()
        #endif
    }

    /// Sends emulator actions; a no-op while not connected.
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
                // Left Ctrl, set-1 scancode 0x1D.
                events.append(.keyboard(scancode: RDPKeyboardScancode(code: 0x1D, isExtended: false), isReleased: !down))
                lock.withLock { ctrlDown = down }
            }
        }
        session.send(events)
        #endif
    }
}
