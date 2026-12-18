import Foundation
import CoreGraphics
import CalibrationKit
import TVTouchProtocol
import DirectControl
import TVInterface
import HandTracking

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
        Task { await startTVSession() }
    }

    func tvDisconnected() {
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
        let w = Int(tv.sizePx.width), h = Int(tv.sizePx.height)
        if let p = try? CalibrationStore(directory: CalibrationStore.defaultDirectory()).load(hostId: "airplay", displayId: "\(w)x\(h)") {
            await install(profile: p)
        } else {
            await runAutoFrame()
            await startCalibration()
        }
        tv.pattern = nil
        startRunning()
    }

    // MARK: Per-frame routing

    func handleTVFrame(_ points: [TouchPointRecord], timeUs: UInt64) {
        guard tv.pattern == nil else { return }    // calibrating: the pattern owns the screen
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
            Task {
                await startCalibration(keepFraming: false)
                tv.pattern = nil
                if profile != nil { startRunning() }
            }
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
