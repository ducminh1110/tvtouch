import Foundation
import CoreGraphics
import CalibrationKit
import TVTouchProtocol
import DirectControl
import TVInterface
import HandTracking
import CaptureKit

/// AirPlay / external-TV mode: the iPhone draws the TV picture itself (remote desktop over
/// RDP + the TV interface with the floating ball), calibrates by showing the patterns on the
/// TV, and routes camera touches to the TV interface or to the computer. No computer-side app.
extension AppModel {
    @MainActor static weak var current: AppModel?

    /// Delay after drawing a calibration pattern before the camera may sample it (AirPlay).
    var tvSettleMs: Int { 450 }

    var tvCalibrationSession: CalibrationSession? {
        guard tvActive else { return nil }
        let w = Int(tv.sizePx.width), h = Int(tv.sizePx.height)
        let ctx = CalibrationContext(hostId: "airplay", displayId: "\(w)x\(h)",
                                     diagonalInch: directTarget?.diagonalInch ?? 55, orientation: "landscapeRight",
                                     videoRotationAngle: Double(camera.videoRotationAngle))
        let ctl = AutoFrameController(camera: camera)
        return CalibrationSession(config: config, context: ctx, display: TVCalibrationDisplay(settleMs: tvSettleMs),
                                  frames: ctl, qrReader: VisionQRReader(), autoFrameCamera: ctl, focusCamera: ctl, exposure: ctl,
                                  crossTaps: PointerCrossTaps(pipeline: pipeline))
    }

    // MARK: Scene lifecycle

    func tvConnected(sizePx: CGSize) {
        tv.connected = true
        tv.sizePx = sizePx
        tvRouter = TVInputRouter(aspect: tv.aspect)
        tvActive = true
        var ui = tv.ui
        ui.panel = directStatus == .connected ? .none : .computers
        tv.ui = ui
        syncTVState()
        tv.relayout()
        logger.log("info", "tv_connected", ["w": .number(sizePx.width), "h": .number(sizePx.height)])
        tvSetupTask?.cancel()
        tvSetupTask = Task { await startTVSession() }
    }

    func tvDisconnected() {
        tvSetupTask?.cancel()
        tvSetupTask = nil
        tv.ui.setup = nil
        rdp?.cancelTouches(timeUs: UInt64(Date().timeIntervalSince1970 * 1e6))
        rdp?.send(emulator.releaseAll())
        tvActive = false
        tv.connected = false
        tv.pattern = nil
        tv.rings = []
        tvRouter.reset()
        logger.log("info", "tv_disconnected", [:])
    }

    private func startTVSession() async {
        try? await camera.configure(lens: .ultraWide, quality: config.fastMode ? .fast : .standard)
        camera.start()
        startFrameLoop()
        await runTVSetup(forceFull: false)
    }

    // MARK: Guided setup on the TV

    /// AirPlay connected → the TV asks for the iPhone to be placed under it, waits until the camera
    /// sees all 4 QR corners, then calibrates with the patterns and the guide on the TV. A stored
    /// profile is reused when the quick 4-QR check finds the phone has not moved (spec §4.2, 4 px).
    /// Failures retry by themselves: nothing on the TV can be touched before calibration.
    func runTVSetup(forceFull: Bool) async {
        let w = Int(tv.sizePx.width), h = Int(tv.sizePx.height)
        let store = try? CalibrationStore(directory: CalibrationStore.defaultDirectory())
        var stored = forceFull ? nil : (try? store?.load(hostId: "airplay", displayId: "\(w)x\(h)")) ?? nil
        while tvActive, !Task.isCancelled {
            guard await waitForPlacement() else { return }
            if let p = stored, let cs = tvCalibrationSession {
                setTVSetup(.calibrating(stepKey: "tv.setup.step.quick", fraction: 0.5))
                var rng = SystemRandomNumberGenerator()
                let q = await cs.runQuick(nonce: CalibrationSession.makeNonce(using: &rng), profile: p)
                logger.log("info", "tv_quick_check", ["ok": .bool(q.success), "shiftPx": .number(q.shiftPx ?? -1)])
                if q.success, let shift = q.shiftPx, shift <= config.driftThresholdPx {
                    await install(profile: p)
                    await finishTVSetup(rmsPx: p.rmsPx)
                    return
                }
                stored = nil    // the phone moved: full calibration
            }
            setTVSetup(.calibrating(stepKey: "tv.setup.step.framing", fraction: 0))
            await runAutoFrame()
            guard !Task.isCancelled, tvActive else { return }
            await startCalibration()
            guard !Task.isCancelled, tvActive else { return }
            if calibFailureHint == nil, profile != nil {
                await finishTVSetup(rmsPx: calibReport?.rmsPx ?? 0)
                return
            }
            let hint = calibFailureHint ?? String(localized: "tv.setup.failed.generic")
            tv.pattern = nil
            for n in stride(from: 5, through: 1, by: -1) {
                setTVSetup(.failed(hint: hint, retryIn: n))
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || !tvActive { return }
            }
        }
    }

    /// Shows the QR frame + "place the iPhone under the TV" until all 4 corners are in view for
    /// ~1.2 s (or 3 of them for 3 s: auto-framing then zooms/moves to fit). False when cancelled.
    private func waitForPlacement() async -> Bool {
        var rng = SystemRandomNumberGenerator()
        let nonce = CalibrationSession.makeNonce(using: &rng)
        tv.pattern = CalibShow(pattern: .frame, nonce: nonce)
        setTVSetup(.place(cornersSeen: 0))
        screen = .alignment    // the phone shows the camera preview to help aiming
        let frames = AutoFrameController(camera: camera)
        let reader = VisionQRReader()
        var stable = 0
        var threeSince: Date?
        while tvActive, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(400))
            guard let f = try? await frames.frame(capturedAfterUs: frames.nowUs()),
                  let codes = try? await reader.detectQRCodes(in: f.image) else { continue }
            let corners = Set(codes.compactMap { c -> Substring? in
                let parts = c.payload.split(separator: ":")
                return parts.count == 4 && parts[0] == "TVT1" && parts[3] == nonce ? parts[1] : nil
            })
            setTVSetup(.place(cornersSeen: corners.count))
            stable = corners.count == 4 ? stable + 1 : 0
            threeSince = corners.count >= 3 ? (threeSince ?? Date()) : nil
            if stable >= 3 || (threeSince.map { Date().timeIntervalSince($0) > 3 } ?? false) { return true }
        }
        return false
    }

    private func finishTVSetup(rmsPx: Double) async {
        tv.pattern = nil
        setTVSetup(.done(rmsPx: rmsPx))
        try? await Task.sleep(for: .seconds(2))
        guard tvActive, !Task.isCancelled else { return }
        setTVSetup(nil)
        syncTVState()
        startRunning()
    }

    private func setTVSetup(_ s: TVSetup?) {
        guard tv.ui.setup != s else { return }
        tv.ui.setup = s
    }

    /// Mirrors calibration progress into the TV guide.
    func tvCalibrationProgress(_ p: CalibrationProgress) {
        guard tvActive, tv.ui.setup != nil else { return }
        let key: String
        switch p.step {
        case .starting, .framing, .focusing, .exposure: key = "tv.setup.step.framing"
        case .qr: key = "tv.setup.step.qr"
        case .dots: key = "tv.setup.step.dots"
        case .fitting, .saving: key = "tv.setup.step.fitting"
        case let .crosses(i, n): setTVSetup(.touchTest(index: i, of: n)); return
        case .done, .failed: return
        }
        setTVSetup(.calibrating(stepKey: key, fraction: p.fraction))
    }

    // MARK: Per-frame routing

    func handleTVFrame(_ points: [TouchPointRecord], timeUs: UInt64) {
        guard tv.pattern == nil, tv.ui.setup == nil else { return }    // calibrating: the guide owns the screen
        let remoteEnabled = rdp != nil && directStatus == .connected && !isPaused
        let o = tvRouter.route(points, elements: tv.elements, modal: tv.ui.isModal, remoteEnabled: remoteEnabled)
        tv.rings = o.rings.map { TVDisplayModel.Ring(id: $0.id, x: $0.x, y: $0.y, touching: $0.touching) }
        if tv.hot != o.hotElement { tv.hot = o.hotElement }
        for e in o.events {
            var s = tv.ui
            let effects = TVController.handle(e, state: &s)
            tv.ui = s
            for eff in effects { perform(eff) }
        }
        guard let rdp, remoteEnabled else { return }
        let pts = TVInputRouter.remap(o.remote, content: tv.contentRect)
        if tv.ui.settings.realTouch, rdp.sendTouch(pts, timeUs: timeUs) {
            if !tv.ui.realTouchActive { tv.ui.realTouchActive = true }
        } else {
            rdp.send(emulator.process(pts, timeUs: timeUs))
        }
    }

    private func perform(_ e: TVEffect) {
        switch e {
        case .connect(let id):
            if let t = directTargets.first(where: { $0.id == id }) { Task { await connectDirect(saved: t) } }
        case let .connectNew(name, host, port, user, password):
            let t = DirectTarget(name: name, host: host, port: port, username: user,
                                 desktopWidth: Int(tv.sizePx.width), desktopHeight: Int(tv.sizePx.height))
            Task { await connectDirect(new: t, password: password) }
        case .deleteComputer(let id):
            if let t = directTargets.first(where: { $0.id == id }) { removeDirect(t) }
        case .disconnect:
            disconnectDirect()
        case .recalibrate:
            rdp?.cancelTouches(timeUs: UInt64(Date().timeIntervalSince1970 * 1e6))
            rdp?.send(emulator.releaseAll())
            tvSetupTask?.cancel()
            tvSetupTask = Task { await runTVSetup(forceFull: true) }
        case .togglePause:
            togglePause()
            rdp?.cancelTouches(timeUs: UInt64(Date().timeIntervalSince1970 * 1e6))
        case .setDetectMode(let m): config.detectMode = m
        case .setSensitivity(let v): config.sensitivity = v
        case let .setFlag(k, v):
            switch k {
            case .hoverCursor: config.hoverMovesCursor = v; emulator.setHover(v)
            case .fastMode: config.fastMode = v
            case .touchVisuals: rdp?.showTouchVisuals = v
            case .realTouch, .showRings, .sensitivity: break
            }
        case .remoteText(let s): rdp?.sendText(s)
        case .remoteKey(let k): rdp?.sendKey(k)
        }
    }

    /// Mirrors app state into the TV interface.
    func syncTVState() {
        var s = tv.ui
        s.computers = directTargets.map { TVComputer(id: $0.id, title: $0.displayName, subtitle: "\($0.username) @ \($0.host)") }
        s.settings.detectMode = config.detectMode
        s.settings.sensitivity = config.sensitivity
        s.settings.hoverCursor = config.hoverMovesCursor
        s.settings.fastMode = config.fastMode
        s.remoteConnected = directStatus == .connected
        s.connectedName = directTarget?.displayName
        s.paused = isPaused
        s.statusKey = switch directStatus {
        case .connecting: "tv.status.connecting"
        case .connected: "tv.status.connected"
        case .failed: "tv.status.failed"
        default: "tv.status.notConnected"
        }
        if case .failed = directStatus { s.panel = .computers }
        if directStatus == .connected, s.panel == .computers { s.panel = .none }
        tv.ui = s
    }

    /// Frame handler for the remote picture when a TV is attached.
    func tvFrameHandler() -> DirectRDPController.FrameHandler {
        let sink = tv.video
        let last = SizeBox()
        return { buffer, w, h in
            sink.enqueue(buffer, visibleWidth: w, visibleHeight: h)
            if last.changed(w, h) {
                Task { @MainActor in TVDisplayModel.shared.remotePictureSize(w, h) }
            }
        }
    }
}

/// Remembers the last remote picture size (any thread).
final class SizeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var w = 0, h = 0
    func changed(_ nw: Int, _ nh: Int) -> Bool {
        lock.withLock { defer { w = nw; h = nh }; return nw != w || nh != h }
    }
}
