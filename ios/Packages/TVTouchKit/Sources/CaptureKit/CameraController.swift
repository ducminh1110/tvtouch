#if canImport(AVFoundation) && os(iOS)
import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CalibrationKit
import TVTouchProtocol

/// One video frame. `CVPixelBuffer` is not Sendable; frames are consumed on one task at a time.
public struct CapturedFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    /// Capture time in µs on the protocol clock (host time = mach_absolute_time, DECISIONS P10).
    public let timestampUs: UInt64
}

/// Zero-copy `LumaPlane` over plane 0 (Y) of a 420f pixel buffer.
public struct PixelBufferLuma: LumaPlane, @unchecked Sendable {
    public let buffer: CVPixelBuffer
    public init(_ b: CVPixelBuffer) { buffer = b }
    public var width: Int { CVPixelBufferGetWidthOfPlane(buffer, 0) }
    public var height: Int { CVPixelBufferGetHeightOfPlane(buffer, 0) }
    public var bytesPerRow: Int { CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) }
    public func withLumaBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        return try body(UnsafeBufferPointer(start: base, count: bytesPerRow * height))
    }
}

public enum CameraError: Error { case noDevice, noFormat, configurationFailed, timeout }

/// AVFoundation camera (spec §3 "Camera", docs/AUTOFRAME.md, docs/RESEARCH.md). All device
/// access happens on `queue`; the class is `@unchecked Sendable` for that reason.
public final class CameraController: NSObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate {
    public let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "tvtouch.camera", qos: .userInteractive)
    private let output = AVCaptureVideoDataOutput()
    private var input: AVCaptureDeviceInput?
    public private(set) var device: AVCaptureDevice?
    public private(set) var lens: CameraLens = .ultraWide
    public private(set) var quality: CaptureQuality = .standard
    public private(set) var videoRotationAngle: CGFloat = 0
    private var continuation: AsyncStream<CapturedFrame>.Continuation?
    private var latest: CapturedFrame?
    /// Screen-quad detector used by auto-framing (QR corners via Vision), set by the app.
    public var screenQuadDetector: (@Sendable (GrayImage) async throws -> Quad?)?

    public override init() { super.init() }

    /// Physical devices only (virtual multi-cam devices switch lenses on their own, RESEARCH.md).
    // Source: https://developer.apple.com/documentation/avfoundation/avcapturedevice/discoverysession
    public static func device(for lens: CameraLens) -> AVCaptureDevice? {
        let type: AVCaptureDevice.DeviceType
        switch lens {
        case .ultraWide: type = .builtInUltraWideCamera
        case .wide: type = .builtInWideAngleCamera
        case .lidarWide: type = .builtInLiDARDepthCamera
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: [type], mediaType: .video, position: .back).devices.first
    }

    public static var availableLensList: [CameraLens] { CameraLens.allCases.filter { device(for: $0) != nil } }

    /// Frames as an async stream (latest-only buffering).
    public func frames() -> AsyncStream<CapturedFrame> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { c in queue.async { self.continuation = c } }
    }

    public func configure(lens: CameraLens, quality: CaptureQuality) async throws {
        try await onQueue { try self.configureLocked(lens: lens, quality: quality) }
    }

    public func start() { queue.async { if !self.session.isRunning { self.session.startRunning() } } }
    public func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async { cont.resume(with: Result { try work() }) }
        }
    }

    private func configureLocked(lens: CameraLens, quality: CaptureQuality) throws {
        guard let dev = Self.device(for: lens) else { throw CameraError.noDevice }
        let infos = dev.formats.enumerated().map { i, f -> FormatInfo in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            return FormatInfo(index: i, width: Int(d.width), height: Int(d.height),
                              maxFps: f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0,
                              fullRange420: sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        }
        guard let (info, fps) = CaptureFormatSelector.select(infos, quality: quality) else { throw CameraError.noFormat }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        if let input { session.removeInput(input) }
        let newInput = try AVCaptureDeviceInput(device: dev)
        guard session.canAddInput(newInput) else { throw CameraError.configurationFailed }
        session.addInput(newInput)
        input = newInput
        if !session.outputs.contains(output) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw CameraError.configurationFailed }
            session.addOutput(output)
        }
        try dev.lockForConfiguration()
        dev.activeFormat = dev.formats[info.index]
        let dur = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
        dev.activeVideoMinFrameDuration = dur
        dev.activeVideoMaxFrameDuration = dur
        // Source: https://developer.apple.com/documentation/avfoundation/avcapturedevice/automaticallyadjustsvideohdrenabled
        if dev.activeFormat.isVideoHDRSupported {
            dev.automaticallyAdjustsVideoHDREnabled = false
            dev.isVideoHDREnabled = false
        }
        // Source: https://developer.apple.com/documentation/avfoundation/avcapturedevice/isgeometricdistortioncorrectionenabled
        if dev.isGeometricDistortionCorrectionSupported { dev.isGeometricDistortionCorrectionEnabled = true }
        dev.unlockForConfiguration()
        if let conn = output.connection(with: .video) {
            if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = .off }
            // Landscape buffers in sensor orientation (iOS 17 rotation API).
            // Source: https://developer.apple.com/documentation/avfoundation/avcaptureconnection/videorotationangle
            if conn.isVideoRotationAngleSupported(0) { conn.videoRotationAngle = 0 }
            videoRotationAngle = conn.videoRotationAngle
        }
        device = dev
        self.lens = lens
        self.quality = quality
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Session clock = host time clock (AVCaptureSession.synchronizationClock); host-time
        // seconds are mach_absolute_time seconds, the protocol clock (MonotonicClock.swift).
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let us = UInt64(max(0, CMTimeGetSeconds(pts) * 1_000_000))
        let frame = CapturedFrame(pixelBuffer: pb, timestampUs: us)
        latest = frame
        continuation?.yield(frame)
    }

    // MARK: Optics

    public func capability(for lens: CameraLens) -> LensCapability? {
        guard let d = lens == self.lens ? device : Self.device(for: lens) else { return nil }
        return LensCapability(lens: lens, upscaleThreshold: Double(d.activeFormat.videoZoomFactorUpscaleThreshold),
                              maxZoomFactor: Double(d.activeFormat.videoMaxZoomFactor),
                              supportsAutoFocus: d.isFocusModeSupported(.autoFocus),
                              supportsCustomLensPosition: d.isLockingFocusWithCustomLensPositionSupported)
    }

    /// Smooth zoom (`ramp(toVideoZoomFactor:withRate:)`, rate 4), waits for the ramp to end.
    public func rampZoom(to z: Double) async throws {
        guard let dev = device else { throw CameraError.noDevice }
        try await onQueue {
            try dev.lockForConfiguration()
            let clamped = min(max(CGFloat(z), dev.minAvailableVideoZoomFactor), dev.maxAvailableVideoZoomFactor)
            dev.ramp(toVideoZoomFactor: clamped, withRate: 4)
            dev.unlockForConfiguration()
        }
        for _ in 0..<100 where dev.isRampingVideoZoom { try await Task.sleep(for: .milliseconds(20)) }
    }

    public func autoFocus(at p: Point2) async throws -> Double {
        guard let dev = device else { throw CameraError.noDevice }
        try await onQueue {
            try dev.lockForConfiguration()
            if dev.isFocusPointOfInterestSupported { dev.focusPointOfInterest = CGPoint(x: p.x, y: p.y) }
            if dev.isFocusModeSupported(.autoFocus) { dev.focusMode = .autoFocus }
            dev.unlockForConfiguration()
        }
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<70 where dev.isAdjustingFocus { try await Task.sleep(for: .milliseconds(20)) }
        return Double(dev.lensPosition)
    }

    public func lockFocus(at position: Double) async throws {
        guard let dev = device else { throw CameraError.noDevice }
        try await onQueue {
            try dev.lockForConfiguration()
            // Source: https://developer.apple.com/documentation/avfoundation/avcapturedevice/setfocusmodelocked(lensposition:completionhandler:)
            dev.setFocusModeLocked(lensPosition: Float(min(max(position, 0), 1)), completionHandler: nil)
            dev.unlockForConfiguration()
        }
        try await Task.sleep(for: .milliseconds(120))
    }

    /// Continuous AE at `p`, then custom lock with duration ≤ 1/120 s and ISO compensation,
    /// then WB lock at current gains.
    public func meterAndLock(at p: Point2) async throws {
        guard let dev = device else { throw CameraError.noDevice }
        try await onQueue {
            try dev.lockForConfiguration()
            if dev.isExposurePointOfInterestSupported { dev.exposurePointOfInterest = CGPoint(x: p.x, y: p.y) }
            if dev.isExposureModeSupported(.continuousAutoExposure) { dev.exposureMode = .continuousAutoExposure }
            dev.unlockForConfiguration()
        }
        try await Task.sleep(for: .milliseconds(400))
        for _ in 0..<50 where dev.isAdjustingExposure { try await Task.sleep(for: .milliseconds(20)) }
        try await onQueue {
            let fmt = dev.activeFormat
            let target = ExposurePlanner.plan(currentDurationS: CMTimeGetSeconds(dev.exposureDuration), currentISO: Double(dev.iso),
                                              minISO: Double(fmt.minISO), maxISO: Double(fmt.maxISO),
                                              minDurationS: CMTimeGetSeconds(fmt.minExposureDuration),
                                              maxDurationS: CMTimeGetSeconds(fmt.maxExposureDuration))
            let iso = Float(target.iso)
            let dur = CMTime(seconds: target.durationS, preferredTimescale: 1_000_000)
            try dev.lockForConfiguration()
            if dev.isExposureModeSupported(.custom) {
                // Source: https://developer.apple.com/documentation/avfoundation/avcapturedevice/setexposuremodecustom(duration:iso:completionhandler:)
                dev.setExposureModeCustom(duration: dur, iso: iso, completionHandler: nil)
            }
            if dev.isWhiteBalanceModeSupported(.locked) {
                // Source: https://developer.apple.com/documentation/avfoundation/avcapturedevice/setwhitebalancemodelocked(with:completionhandler:)
                dev.setWhiteBalanceModeLocked(with: dev.deviceWhiteBalanceGains, completionHandler: nil)
            }
            dev.unlockForConfiguration()
        }
    }

    public func snapshot() -> OpticsSnapshot {
        guard let d = device else { return OpticsSnapshot(lens: lens, zoomFactor: 1) }
        let g = d.deviceWhiteBalanceGains
        return OpticsSnapshot(lens: lens, zoomFactor: Double(d.videoZoomFactor), lensPosition: Double(d.lensPosition),
                              exposureDurationS: CMTimeGetSeconds(d.exposureDuration), iso: Double(d.iso),
                              wbGains: WhiteBalanceGains(red: Double(g.redGain), green: Double(g.greenGain), blue: Double(g.blueGain)))
    }

    /// Latest frame copied to a `GrayImage` (calibration, auto-framing).
    public func latestGray(after us: UInt64, timeout: Duration = .seconds(2)) async throws -> (GrayImage, UInt64) {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let f = latest, f.timestampUs >= us { return (GrayImage(copying: PixelBufferLuma(f.pixelBuffer)), f.timestampUs) }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw CameraError.timeout
    }
}

/// Adapts `CameraController` to CalibrationKit's camera protocols (auto-framing, focus sweep,
/// exposure lock, frame source).
public struct AutoFrameController: AutoFrameCamera, FocusCamera, ExposureControl, CalibrationFrameSource {
    public let camera: CameraController
    private let clock = SystemMonotonicClock()

    public init(camera: CameraController) { self.camera = camera }

    public func currentLens() async -> CameraLens { camera.lens }
    public func currentZoom() async -> Double { Double(camera.device?.videoZoomFactor ?? 1) }
    public func availableLenses() async -> [LensCapability] {
        CameraController.availableLensList.filter { $0 != .lidarWide }.compactMap { camera.capability(for: $0) }
    }
    public func apply(lens: CameraLens, zoom: Double) async throws {
        if lens != camera.lens {
            try await camera.configure(lens: lens, quality: camera.quality)
            try await Task.sleep(for: .milliseconds(300))
        }
        try await camera.rampZoom(to: zoom)
    }
    public func detectScreenQuad() async throws -> Quad? {
        let (img, _) = try await camera.latestGray(after: clock.nowUs())
        guard let q = try await camera.screenQuadDetector?(img) else { return nil }
        let w = Double(img.width), h = Double(img.height)
        return q.map { Point2($0.x / w, $0.y / h) }
    }
    public func focusCapability() async -> (autoFocus: Bool, customLensPosition: Bool) {
        let c = camera.capability(for: camera.lens)
        return (c?.supportsAutoFocus ?? false, c?.supportsCustomLensPosition ?? false)
    }
    public func autoFocus(at point: Point2) async throws -> Double { try await camera.autoFocus(at: point) }
    public func lockFocus(at lensPosition: Double) async throws { try await camera.lockFocus(at: lensPosition) }
    public func lockFocusAtCurrent() async throws -> Double? {
        guard let p = camera.device?.lensPosition else { return nil }
        try await camera.lockFocus(at: Double(p))
        return Double(p)
    }
    /// Whole-frame focus measure; `CalibrationSession` wraps this camera in `QuadSharpnessCamera`
    /// to measure over the screen quad instead.
    public func measureSharpness() async throws -> Double {
        let (img, _) = try await camera.latestGray(after: clock.nowUs())
        return SharpnessMetric.varianceOfLaplacian(img)
    }
    public func meterAndLock(at point: Point2) async throws {
        try await camera.meterAndLock(at: point)
    }
    public func snapshot() async -> OpticsSnapshot { camera.snapshot() }
    public func frame(capturedAfterUs timeUs: UInt64) async throws -> CalibrationFrame {
        let (img, ts) = try await camera.latestGray(after: timeUs)
        return CalibrationFrame(image: img, timestampUs: ts)
    }
    public func nowUs() -> UInt64 { clock.nowUs() }
}
#endif
