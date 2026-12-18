import Foundation
import CoreGraphics
import CalibrationKit
import DirectControl
import TVTouchProtocol
#if canImport(Vision)
import Vision
#endif

/// Thread-safe wrapper so the frame loop (off the main actor) can drive the emulator.
final class EmulatorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var emulator = PointerEmulator(desktopWidth: 1920, desktopHeight: 1080)

    func reset(width: Int, height: Int) {
        lock.withLock { emulator = PointerEmulator(desktopWidth: width, desktopHeight: height) }
    }
    func process(_ points: [TouchPointRecord], timeUs: UInt64) -> [PointerAction] {
        lock.withLock { emulator.process(points: points, timeMs: Double(timeUs) / 1000) }
    }
    func releaseAll() -> [PointerAction] { lock.withLock { emulator.releaseAll() } }
    func setHover(_ on: Bool) { lock.withLock { emulator.config.hoverMovesCursor = on } }
}

/// Server-certificate question shown to the user (trust on first use, pinned afterwards).
final class CertificatePrompt: Identifiable, @unchecked Sendable {
    let id = UUID()
    let host: String
    let sha256: String
    let trustedBySystem: Bool
    private let done = DispatchSemaphore(value: 0)
    private var accepted = false

    init(host: String, sha256: String, trustedBySystem: Bool) {
        self.host = host
        self.sha256 = sha256
        self.trustedBySystem = trustedBySystem
    }
    func answer(_ ok: Bool) { accepted = ok; done.signal() }
    /// Blocks the RDP connection thread (never the main thread) until the user answers.
    func wait() -> Bool { _ = done.wait(timeout: .now() + 120); return accepted }
}

extension AppModel {
    func connectDirect(saved t: DirectTarget) async {
        guard let pw = directStore.password(for: t) else {
            alert = AlertInfo(title: String(localized: "direct.title"), message: String(localized: "direct.error.password"))
            return
        }
        await connectDirect(new: t, password: pw)
    }

    func connectDirect(new target: DirectTarget, password: String) async {
        let keepTV = tvActive
        if !keepTV { await disconnect() } else { rdp?.disconnect(); rdp = nil }
        var t = target
        if keepTV {
            // AirPlay: ask the computer for a desktop exactly the TV's size ("scale theo size tivi").
            t.desktopWidth = Int(tv.sizePx.width)
            t.desktopHeight = Int(tv.sizePx.height)
        }
        directTarget = t
        directStore.save(t, password: password)
        directTargets = directStore.all()
        connectedHostName = t.displayName
        emulator.reset(width: t.desktopWidth, height: t.desktopHeight)
        let targetId = t.id
        let controller = DirectRDPController(
            onStatus: { [weak self] st in Task { @MainActor in self?.directStatusChanged(st) } },
            approveCertificate: { [weak self] sha, trusted in
                let prompt = CertificatePrompt(host: t.host, sha256: sha, trustedBySystem: trusted)
                Task { @MainActor in self?.certificatePrompt = prompt }
                let ok = prompt.wait()
                if ok { Task { @MainActor in self?.pinCertificate(sha, targetId: targetId) } }
                return ok
            })
        rdp = controller
        logger.log("info", "direct_connect", ["host": .string(t.host), "port": .number(Double(t.port)), "tv": .bool(keepTV)])
        if keepTV {
            controller.onFrame = tvFrameHandler()
            controller.showTouchVisuals = tv.ui.settings.touchVisuals
            tv.ui.realTouchActive = false
            syncTVState()
        }
        controller.connect(target: t, password: password)
        if keepTV { return }   // the TV session already runs camera, calibration and routing
        try? await camera.configure(lens: .ultraWide, quality: config.fastMode ? .fast : .standard)
        camera.start()
        startFrameLoop()
        screen = .directCorners
    }

    func disconnectDirect() {
        if let r = rdp { r.send(emulator.releaseAll()); r.disconnect() }
        rdp = nil
        directTarget = nil
        directStatus = .idle
        if tvActive {
            tv.hasPicture = false
            tv.video.clear()
            syncTVState()
        } else {
            screen = .directConnect
        }
    }

    func removeDirect(_ t: DirectTarget) {
        directStore.remove(t)
        directTargets = directStore.all()
        if tvActive { syncTVState() }
    }

    /// Corner handles (normalized, top-left origin) → calibration profile → running.
    func finishDirectCorners(_ corners: [CGPoint]) {
        guard let t = directTarget else { return }
        Task {
            guard let frame = try? await camera.latestGray(after: 0) else { return }
            let gray = frame.0
            let w = gray.width, h = gray.height
            let pts = corners.map { Point2($0.x * Double(w), $0.y * Double(h)) }
            let quad = Quad(topLeft: pts[0], topRight: pts[1], bottomRight: pts[2], bottomLeft: pts[3])
            let scale = 8
            let thumb = BorderRegistration.maskedThumbnail(gray, screenQuad: quad, scale: scale)
            let border = BorderRegistration.borderMean(thumb, screenQuadInThumb: quad.map { $0 / Double(scale) })
            guard let p = ManualCornerCalibration.profile(
                corners: pts, cameraWidth: w, cameraHeight: h, target: t, optics: camera.snapshot(),
                referenceThumbnail: thumb, thumbnailScale: scale, borderMean: border) else {
                alert = AlertInfo(title: String(localized: "direct.title"), message: String(localized: "direct.error.corners"))
                return
            }
            await install(profile: p)
            startRunning()
        }
    }

    /// Suggests the TV outline with Vision rectangle detection (VNDetectRectanglesRequest,
    /// https://developer.apple.com/documentation/vision/vndetectrectanglesrequest).
    func suggestScreenCorners() async -> [CGPoint]? {
        #if canImport(Vision)
        guard let frame = try? await camera.latestGray(after: 0), let cg = frame.0.cgImage() else { return nil }
        let req = VNDetectRectanglesRequest()
        req.minimumAspectRatio = 0.4
        req.maximumAspectRatio = 1.0
        req.minimumSize = 0.3
        req.maximumObservations = 1
        req.minimumConfidence = 0.5
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
        guard let r = req.results?.first else { return nil }
        // Vision: normalized, bottom-left origin → flip to top-left.
        return [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft].map { CGPoint(x: $0.x, y: 1 - $0.y) }
        #else
        return nil
        #endif
    }

    func directNeedsCorners() {
        rdp?.send(emulator.releaseAll())
        if !isPaused { togglePause() }
        screen = .directCorners
        alert = AlertInfo(title: String(localized: "drift.title"), message: String(localized: "direct.drift.message"))
    }

    private func pinCertificate(_ sha: String, targetId: UUID) {
        guard var t = directTarget, t.id == targetId else { return }
        t.pinnedCertSHA256 = sha
        directTarget = t
        directStore.save(t, password: nil)
        directTargets = directStore.all()
    }

    private func directStatusChanged(_ st: DirectRDPController.Status) {
        directStatus = st
        defer { if tvActive { syncTVState() } }
        switch st {
        case .connected: connectionStatus = String(localized: "host.status.connected")
        case .connecting: connectionStatus = String(localized: "host.status.connecting")
        case .failed(let why):
            connectionStatus = String(localized: "host.status.failed")
            logger.log("error", "direct_failed", ["error": .string(why)])
            alert = AlertInfo(title: String(localized: "host.status.failed"), message: why)
            if screen == .running && !tvActive { stopRunning() }
        case .closed:
            connectionStatus = String(localized: "host.status.disconnected")
        case .idle: break
        }
    }
}

extension GrayImage {
    /// 8-bit grayscale CGImage (for Vision requests on a thumbnail/frame copy).
    func cgImage() -> CGImage? {
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: bytesPerRow,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
