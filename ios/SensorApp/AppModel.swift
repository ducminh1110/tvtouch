import SwiftUI
import UIKit
import Observation
import TVTouchProtocol
import Transport
import CalibrationKit
import TouchEngine
import HandTracking
import CaptureKit
import Diagnostics
import DirectControl
import TVInterface

/// App-wide state and orchestration: camera → pipeline actor → TouchSender (spec §3).
@Observable @MainActor
final class AppModel {
    enum Screen { case welcome, hostPicker, alignment, calibration, running, directConnect, directCorners }
    struct AlertInfo { var title: String; var message: String }

    // Navigation / UI
    var screen: Screen = .welcome
    var showSettings = false
    var alert: AlertInfo?

    // Discovery & pairing
    var discovered: [DiscoveredHost] = []
    var pairedHosts: [PairedHost] = []
    var connectionStatus: String = String(localized: "host.status.idle")
    var connectedHostName: String?
    var displays: [DisplayInfo] = []

    // Alignment
    var detectedQuad: Quad?          // normalized, top-left origin
    var framing: AutoFrameDecision?
    var sharpnessLight: TrafficLight = .red
    var lightLight: TrafficLight = .red
    var isFraming = false
    var lensName: String { camera.lens.rawValue }
    var zoomFactor: Double = 1

    // Calibration
    var calibProgress: CalibrationProgress?
    var calibReport: CalibrationReport?
    var calibFailureHint: String?

    // Running
    var isPaused = false
    var fps: Double = 0
    var processingMs: Double = 0
    var latencyMs: Double?
    var thermal: ThermalLevel = .nominal
    var batteryWarning = false
    var debugTracks: [TrackDebugInfo] = []
    var reflectionFallback = false

    // Direct control (RDP, no Host) — see AppModel+Direct.swift
    var directTargets: [DirectTarget] = []
    var directStatus: DirectRDPController.Status = .idle
    var directTarget: DirectTarget?
    var certificatePrompt: CertificatePrompt?
    var isDirectMode: Bool { directTarget != nil }
    let directStore = DirectTargetStore()
    var rdp: DirectRDPController?
    let emulator = EmulatorBox()

    // AirPlay / external TV — see AppModel+TV.swift
    var tvActive = false
    var tvRouter = TVInputRouter(aspect: 16.0 / 9)
    /// The TV placement + calibration guide (AppModel+TV).
    var tvSetupTask: Task<Void, Never>?
    let tv = TVDisplayModel.shared

    // Settings
    var config: TouchConfig { didSet { configChanged() } }
    var debugOverlay = false
    var debugExportEnabled = false
    var lidarAvailable: Bool { CameraController.device(for: .lidarWide) != nil }

    // Services
    let camera = CameraController()
    let pairing = PairingStore(store: KeychainSecretStore())
    let logger: JSONLogger
    private let browser = BonjourBrowser()
    private let qr = VisionQRReader()
    let pipeline: PipelineActor
    private var channel: ControlChannel?
    private var sender: TouchSender?
    private var session: SessionInfo?
    private(set) var profile: CalibrationProfile?
    private var drift: DriftMonitor?
    private var perf = PerformanceMonitor()
    private var frameTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var driftTask: Task<Void, Never>?
    var savedBrightness: CGFloat?
    private var lastFrameGray: (GrayImage, UInt64)?
    private let clock = SystemMonotonicClock()

    init() {
        let stored = UserDefaults.standard.data(forKey: "touchConfig").flatMap { try? JSONDecoder().decode(TouchConfig.self, from: $0) }
        let cfg = stored ?? TouchConfig()
        config = cfg
        pipeline = PipelineActor(config: cfg)
        let logDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("logs")
        logger = JSONLogger(directory: logDir)
        pairedHosts = pairing.allHosts()
        directTargets = directStore.all()
        camera.screenQuadDetector = { [qr] img in
            let codes = try await qr.detectQRCodes(in: img)
            guard let r = CalibrationQRCorners.correspondences(from: codes, nonce: nil) else { return nil }
            return CalibrationQRCorners.screenQuad(r.homography, widthPx: Double(r.displayWidthPx), heightPx: Double(r.displayHeightPx))
        }
        observeSystem()
        AppModel.current = self
        if let px = tv.pendingConnectSize {
            tv.pendingConnectSize = nil
            tvConnected(sizePx: px)
        }
    }

    // MARK: Discovery / connection

    func startBrowsing() {
        browser.start { [weak self] hosts in Task { @MainActor in self?.discovered = hosts } }
    }

    func stopBrowsing() { browser.stop() }

    func connect(host: DiscoveredHost) async {
        if let id = host.hostId, let secret = pairing.secret(for: id) {
            await connect(endpoint: host.endpoint, credential: PairingCredential(mode: .known, secret: secret, expectedHostId: id))
        } else {
            alert = AlertInfo(title: String(localized: "host.needPairing.title"), message: String(localized: "host.needPairing.message"))
        }
    }

    func connect(paired: PairedHost) async {
        guard let secret = pairing.secret(for: paired.hostId) else { return }
        let ep: HostEndpoint
        if let d = discovered.first(where: { $0.hostId == paired.hostId }) { ep = d.endpoint }
        else if let h = paired.lastHost { ep = .hostPort(host: h, port: paired.lastPort ?? PairingURI.defaultTCPPort) }
        else { return }
        await connect(endpoint: ep, credential: PairingCredential(mode: .known, secret: secret, expectedHostId: paired.hostId))
    }

    func connect(pairingURI string: String) async {
        guard let uri = try? PairingURI.parse(string) else {
            alert = AlertInfo(title: String(localized: "host.qr.invalid"), message: string.prefix(60).description)
            return
        }
        await connect(endpoint: .hostPort(host: uri.host, port: uri.port), credential: .qr(uri))
    }

    func connect(code: String, host: DiscoveredHost) async {
        guard CodePairing.isValidCode(code), let id = host.hostId else {
            alert = AlertInfo(title: String(localized: "host.code.invalid"), message: "")
            return
        }
        await connect(endpoint: host.endpoint, credential: .code(code, hostId: id))
    }

    func connect(manualIP: String) async {
        // Manual IP needs a known pairing for that address, otherwise the user scans the QR.
        if let p = pairedHosts.first(where: { $0.lastHost == manualIP }) { await connect(paired: p); return }
        alert = AlertInfo(title: String(localized: "host.needPairing.title"), message: String(localized: "host.needPairing.message"))
    }

    private func connect(endpoint: HostEndpoint, credential: PairingCredential) async {
        await disconnect()
        connectionStatus = String(localized: "host.status.connecting")
        let identity = DeviceIdentity(deviceId: pairing.deviceId(), deviceName: UIDevice.current.name)
        let lidar = lidarAvailable
        let ch = ControlChannel(connector: NWStreamConnector(), identity: identity) {
            Hello(model: Self.modelIdentifier(), appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
                  deviceName: identity.deviceName, capabilities: Capabilities(lidar: lidar, maxFps: 120, maxTouches: 10))
        }
        channel = ch
        eventTask = Task { [weak self] in
            for await e in ch.events { await self?.handle(e) }
        }
        do {
            let info = try await ch.connect(to: endpoint, credential: credential)
            await sessionEstablished(info)
        } catch {
            connectionStatus = String(localized: "host.status.failed")
            alert = AlertInfo(title: String(localized: "host.status.failed"), message: "\(error)")
            logger.log("error", "connect_failed", ["error": .string("\(error)")])
        }
    }

    private func sessionEstablished(_ info: SessionInfo) async {
        session = info
        connectedHostName = info.hostName
        displays = info.helloAck.displays
        connectionStatus = String(localized: "host.status.connected")
        let host = PairedHost(hostId: info.hostId, hostName: info.hostName, lastHost: info.remoteHost,
                              lastPort: PairingURI.defaultTCPPort, lastConnectedAt: Date())
        if let secret = info.newPairingSecret ?? pairing.secret(for: info.hostId) {
            try? pairing.save(host, secret: secret)
        }
        pairedHosts = pairing.allHosts()
        for m in info.earlyMessages { await handle(.message(m)) }
        if let remote = info.remoteHost {
            let s = TouchSender(keys: info.keys, sink: NWDatagramSink(host: remote, port: UInt16(info.helloAck.udpPort)),
                                heartbeatHz: config.heartbeatHz)
            sender = s
            await s.start()
        }
        logger.log("info", "connected", ["hostId": .string(info.hostId)])
        let displayId = info.helloAck.selectedDisplayId ?? displays.first?.id ?? "0"
        if let p = try? CalibrationStore(directory: CalibrationStore.defaultDirectory()).load(hostId: info.hostId, displayId: displayId) {
            await install(profile: p)
        }
        try? await camera.configure(lens: profile?.optics.lens ?? .ultraWide, quality: config.fastMode ? .fast : .standard)
        camera.start()
        startFrameLoop()
        screen = .alignment
    }

    func disconnect() async {
        frameTask?.cancel(); eventTask?.cancel(); driftTask?.cancel()
        await sender?.stop()
        await channel?.close()
        sender = nil; channel = nil; session = nil
        if let r = rdp { r.send(emulator.releaseAll()); r.disconnect() }
        rdp = nil; directTarget = nil; directStatus = .idle
    }

    private func handle(_ e: ControlEvent) async {
        switch e {
        case .paired(let hostId, let hostName, let secret):
            try? pairing.save(PairedHost(hostId: hostId, hostName: hostName, lastHost: nil, lastPort: nil), secret: secret)
            pairedHosts = pairing.allHosts()
        case .pairPending:
            connectionStatus = String(localized: "host.status.pending")
        case .clock(_, let rtt):
            latencyMs = Double(rtt) / 2000
        case .disconnected(_, let willRetry):
            connectionStatus = willRetry ? String(localized: "host.status.reconnecting") : String(localized: "host.status.disconnected")
        case .reconnecting:
            connectionStatus = String(localized: "host.status.reconnecting")
        case .connected:
            connectionStatus = String(localized: "host.status.connected")
        case .message(let m):
            switch m {
            case .config(let c): config = config.merged(with: c.touch)
            case .calibStart(let s): await startCalibration(keepFraming: s.mode != .full)
            case .displayChanged(let d):
                if let action = drift?.observe(.displayChanged(needsRecalibration: d.needsRecalibration)) { await act(on: action) }
            case .bye: connectionStatus = String(localized: "host.status.disconnected")
            default: break
            }
        }
    }

    // MARK: Frames

    func startFrameLoop() {
        frameTask?.cancel()
        let stream = camera.frames()
        frameTask = Task { [weak self] in
            var lastPreview: UInt64 = 0
            for await frame in stream {
                guard let self else { return }
                // On a TV the interface stays touchable while paused (pause only stops input to the PC).
                let running = await MainActor.run { self.screen == .running && (!self.isPaused || self.tvActive) }
                if running {
                    let (out, ms) = await self.pipeline.process(frame, depth: nil)
                    if await MainActor.run(body: { self.tvActive }) {
                        await MainActor.run { self.handleTVFrame(out.points, timeUs: frame.timestampUs) }
                    } else if let rdp = await MainActor.run(body: { self.rdp }) {
                        rdp.send(self.emulator.process(out.points, timeUs: frame.timestampUs))
                    } else {
                        await self.sender?.send(points: out.points, captureTimeUs: frame.timestampUs)
                    }
                    await MainActor.run { self.frameProcessed(out, ms: ms, t: Double(frame.timestampUs) / 1e6) }
                } else if frame.timestampUs - lastPreview > 250_000 {
                    lastPreview = frame.timestampUs
                    let gray = GrayImage.downscale(PixelBufferLuma(frame.pixelBuffer), factor: 4)
                    await MainActor.run { self.updateAlignment(gray: gray, t: frame.timestampUs) }
                }
            }
        }
    }

    private func frameProcessed(_ out: PipelineOutput, ms: Double, t: Double) {
        perf.record(frameTimeSec: t, processingMs: ms)
        fps = perf.fps
        processingMs = perf.meanProcessingMs
        reflectionFallback = out.reflectionAutoDisabled
        if debugOverlay { debugTracks = out.debug }
        if !out.points.isEmpty, let a = drift?.observe(.touchActivity(timeS: t)) { Task { await act(on: a) } }
    }

    private func updateAlignment(gray: GrayImage, t: UInt64) {
        lastFrameGray = (gray, t)
        let mean = gray.mean
        lightLight = mean < 25 ? .red : (mean < 45 ? .yellow : .green)
        let s = SharpnessMetric.varianceOfLaplacian(gray, roi: detectedQuad.map { q in q.map { Point2($0.x * Double(gray.width), $0.y * Double(gray.height)) } })
        sharpnessLight = s >= config.autoframeMinSharpness ? .green : (s >= config.autoframeMinSharpness / 2 ? .yellow : .red)
        zoomFactor = Double(camera.device?.videoZoomFactor ?? 1)
    }

    // MARK: Auto-framing & calibration

    private var calibrationSession: CalibrationSession? {
        if tvActive { return tvCalibrationSession }
        guard let channel, let session else { return nil }
        let displayId = session.helloAck.selectedDisplayId ?? displays.first?.id ?? "0"
        let ctx = CalibrationContext(hostId: session.hostId, displayId: displayId,
                                     diagonalInch: session.helloAck.diagonalInch, orientation: "landscapeRight",
                                     videoRotationAngle: Double(camera.videoRotationAngle))
        let ctl = AutoFrameController(camera: camera)
        return CalibrationSession(config: config, context: ctx, display: ChannelCalibrationDisplay(channel: channel),
                                  frames: ctl, qrReader: qr, autoFrameCamera: ctl, focusCamera: ctl, exposure: ctl,
                                  crossTaps: PointerCrossTaps(pipeline: pipeline))
    }

    /// "Tự căn khung": shows the QR frame on the TV and runs the auto-framing loop.
    func runAutoFrame() async {
        let display: any CalibrationDisplay
        if tvActive { display = TVCalibrationDisplay(settleMs: tvSettleMs) }
        else if let channel { display = ChannelCalibrationDisplay(channel: channel) }
        else { return }
        isFraming = true
        defer { isFraming = false }
        var rng = SystemRandomNumberGenerator()
        let nonce = CalibrationSession.makeNonce(using: &rng)
        do {
            try await display.begin(mode: .frame)
            _ = try await display.show(CalibShow(pattern: .qr, nonce: nonce))
            let outcome = try await AutoFrameLoop(framer: AutoFramer(config: config)).run(camera: AutoFrameController(camera: camera))
            switch outcome {
            case .framed(let d), .tooClose(let d):
                framing = d
                detectedQuad = d.predictedQuad
                if d.tooClose { alert = AlertInfo(title: String(localized: "align.tooClose.title"), message: String(localized: "align.tooClose.message")) }
            case .screenNotFound:
                alert = AlertInfo(title: String(localized: "align.notFound.title"), message: String(localized: "align.notFound.message"))
            }
            try await display.hide()
        } catch {
            logger.log("error", "autoframe_failed", ["error": .string("\(error)")])
        }
    }

    func startCalibration(keepFraming: Bool = false) async {
        guard let cs = calibrationSession else { return }
        screen = .calibration
        calibFailureHint = nil
        calibReport = nil
        await sender?.setCalibrating(true)
        await pipeline.releaseAll()
        var rng = SystemRandomNumberGenerator()
        let outcome = await cs.runFull(nonce: CalibrationSession.makeNonce(using: &rng), keepFraming: keepFraming) { [weak self] p in
            Task { @MainActor in self?.calibProgress = p; self?.tvCalibrationProgress(p) }
        }
        await sender?.setCalibrating(false)
        switch outcome {
        case .success(let p, let report):
            calibReport = report
            try? CalibrationStore(directory: CalibrationStore.defaultDirectory()).save(p)
            await install(profile: p)
            logger.log("info", "calibrated", ["rmsPx": .number(report.rmsPx), "dots": .number(Double(report.dotsFound))])
        case .failure(let reason, let hintKey, let report):
            calibReport = report
            _ = hintKey
            calibFailureHint = CalibrationValidator.hintText(for: reason, vietnamese: Locale.current.language.languageCode?.identifier != "en")
            logger.log("warn", "calibration_failed", ["reason": .string(reason.rawValue)])
        }
    }

    func install(profile p: CalibrationProfile) async {
        profile = p
        await pipeline.setProfile(p, config: config)
        drift = DriftMonitor(config: config, referenceCoverage: p.screenQuad.area / Double(p.cameraWidth * p.cameraHeight),
                             referenceBorderMean: p.referenceBorderMean)
        let w = Double(p.cameraWidth), h = Double(p.cameraHeight)
        detectedQuad = p.screenQuad.map { Point2($0.x / w, $0.y / h) }
    }

    // MARK: Running

    func startRunning() {
        guard profile != nil else { return }
        screen = .running
        isPaused = false
        UIApplication.shared.isIdleTimerDisabled = true
        savedBrightness = UIScreen.main.brightness
        UIScreen.main.brightness = 0.1
        Task { await sender?.setPaused(false); await channel?.sendState(.running) }
        startDriftChecks()
    }

    func stopRunning() {
        UIApplication.shared.isIdleTimerDisabled = false
        if let b = savedBrightness { UIScreen.main.brightness = b; savedBrightness = nil }
        driftTask?.cancel()
        rdp?.send(emulator.releaseAll())
        screen = isDirectMode ? .directCorners : .alignment
    }

    func togglePause() {
        isPaused.toggle()
        let paused = isPaused
        if paused { rdp?.send(emulator.releaseAll()) }
        Task {
            await sender?.setPaused(paused)
            if paused { await pipeline.reset() }
            await channel?.sendState(paused ? .paused : .running)
        }
    }

    /// Border registration every `driftCheckIntervalSec` (docs/AUTOFRAME.md drift table).
    private func startDriftChecks() {
        driftTask?.cancel()
        driftTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(for: .seconds(await self.config.driftCheckIntervalSec))
                await self.checkDrift()
            }
        }
    }

    private func checkDrift() async {
        guard let p = profile, let ref = p.referenceThumbnail, var monitor = drift,
              let frame = try? await camera.latestGray(after: clock.nowUs() - 100_000) else { return }
        let thumb = BorderRegistration.maskedThumbnail(frame.0, screenQuad: p.screenQuad, scale: p.referenceThumbnailScale)
        let t = Double(frame.1) / 1e6
        var action = monitor.observe(.borderBrightness(mean: BorderRegistration.borderMean(thumb, screenQuadInThumb: p.screenQuad.map { $0 / Double(p.referenceThumbnailScale) }), timeS: t))
        if action == .none, let shift = BorderRegistration.translation(reference: ref, current: thumb) {
            action = monitor.observe(.registration(shiftPx: shift.length * Double(p.referenceThumbnailScale), timeS: t))
        }
        drift = monitor
        await act(on: action)
    }

    private func act(on action: DriftAction) async {
        // Direct mode has no Host to show calibration patterns: ask for the corners again.
        if isDirectMode, !tvActive, Self.needsPatterns(action) {
            directNeedsCorners()
            return
        }
        switch action {
        case .none, .accept: break
        case .remeterExposure:
            try? await AutoFrameController(camera: camera).meterAndLock(at: Point2(0.5, 0.5))
        case .quickRecalibrate, .fullCalibrate:
            await startCalibration(keepFraming: true)
            if profile != nil { startRunning() }
        case .reframeAndFullCalibrate:
            await startCalibration(keepFraming: false)
            if profile != nil { startRunning() }
        case .askUser:
            if !isPaused { togglePause() }
            alert = AlertInfo(title: String(localized: "drift.title"), message: String(localized: "drift.message"))
        }
    }

    // MARK: System events

    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .background {
            rdp?.send(emulator.releaseAll())
            Task { await sender?.setPaused(true); await pipeline.reset(); await channel?.sendState(.paused) }
            isPaused = true
        }
    }

    private func observeSystem() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.thermalChanged() }
        }
        NotificationCenter.default.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.batteryChanged() }
        }
    }

    private func thermalChanged() {
        thermal = PerformanceMonitor.thermalLevel(rawValue: ProcessInfo.processInfo.thermalState.rawValue)
        switch thermal {
        case .serious:
            Task { try? await camera.configure(lens: camera.lens, quality: .thermalReduced) }
        case .critical:
            if !isPaused { togglePause() }
            alert = AlertInfo(title: String(localized: "thermal.critical.title"), message: String(localized: "thermal.critical.message"))
        default: break
        }
    }

    private func batteryChanged() {
        let d = UIDevice.current
        batteryWarning = PerformanceMonitor.batteryWarning(level: d.batteryLevel, charging: d.batteryState == .charging || d.batteryState == .full)
    }

    private func configChanged() {
        if let d = try? JSONEncoder().encode(config) { UserDefaults.standard.set(d, forKey: "touchConfig") }
        let c = config
        Task { await pipeline.setConfig(c) }
        drift?.thresholdPx = c.driftThresholdPx
        drift?.autoRecalibrate = c.autoRecalibrateEnabled
    }

    func sendConfigToHost() {
        let c = config
        Task { _ = try? await channel?.send(ConfigMessage(full: c)) }
    }

    nonisolated static func needsPatterns(_ a: DriftAction) -> Bool {
        switch a {
        case .quickRecalibrate, .fullCalibrate, .reframeAndFullCalibrate: true
        default: false
        }
    }

    nonisolated static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
}

extension ControlChannel {
    func sendState(_ s: SensorRunState) async { _ = try? await send(StateMessage(state: s, reason: nil)) }
}
