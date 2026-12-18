import Foundation
import TVTouchProtocol

// MARK: - Abstract collaborators

/// The Host side of calibration: `calib_start`, `calib_show` (awaiting `calib_shown`),
/// `calib_hide`, `calib_result`. Implemented over `ControlChannel` by the app.
public protocol CalibrationDisplay: Sendable {
    func begin(mode: CalibrationMode) async throws
    func show(_ request: CalibShow) async throws -> CalibShown
    func hide() async throws
    func report(_ result: CalibResult) async throws
}

/// A luma frame captured during calibration.
public struct CalibrationFrame: Sendable {
    public var image: GrayImage
    /// Capture time on the Sensor clock (µs).
    public var timestampUs: UInt64
    public init(image: GrayImage, timestampUs: UInt64) {
        self.image = image
        self.timestampUs = timestampUs
    }
}

/// Camera frames for calibration.
public protocol CalibrationFrameSource: Sendable {
    /// The first frame whose capture started at or after `timeUs`.
    func frame(capturedAfterUs timeUs: UInt64) async throws -> CalibrationFrame
    /// Current time on the same clock as `timestampUs`.
    func nowUs() -> UInt64
}

/// QR code detection (Vision `VNDetectBarcodesRequest` on device).
public protocol QRCodeReader: Sendable {
    func detectQRCodes(in image: GrayImage) async throws -> [DetectedQRCode]
}

/// Exposure/white-balance lock and the optical snapshot (CaptureKit on device).
public protocol ExposureControl: Sendable {
    /// Continuous AE at `point` (normalized) while the pattern is shown, then the custom lock of
    /// docs/AUTOFRAME.md and a WB lock at the current gains.
    func meterAndLock(at point: Point2) async throws
    /// Current lens, zoom, lens position, exposure, ISO and WB gains.
    func snapshot() async -> OpticsSnapshot
}

/// Waits for the user to tap a test cross (spec §4.1 step 8).
public protocol CrossTapSource: Sendable {
    /// Returns where the fingertip that touched/dwelt near `target` maps on the screen
    /// (normalized, *without* any touch-offset correction), or `nil` on timeout/skip.
    func waitForTap(target: Point2, mapper: ScreenMapper, timeout: Duration) async throws -> Point2?
}

// MARK: - Progress and results

public enum CalibrationStep: Sendable, Equatable {
    case starting
    case framing(iteration: Int)
    case focusing
    case exposure
    case qr
    case dots(round: Int, of: Int)
    case fitting
    case crosses(index: Int, of: Int)
    case saving
    case done
    case failed(CalibFailureReason)
}

public struct CalibrationProgress: Sendable, Equatable {
    public var step: CalibrationStep
    /// 0…1 overall progress.
    public var fraction: Double
    public var rmsPx: Double?
    public var dotsFound: Int?
}

/// Summary for the UI / logs.
public struct CalibrationReport: Sendable, Equatable {
    public var rmsPx: Double
    public var dotsFound: Int
    public var dotsTotal: Int
    public var sharpness: Double?
    public var framing: AutoFrameDecision?
    public var usedCorrectionGrid: Bool
    public var crossesMeasured: Int
    public var durationS: Double
}

public enum CalibrationOutcome: Sendable {
    case success(CalibrationProfile, CalibrationReport)
    case failure(reason: CalibFailureReason, hintKey: String, report: CalibrationReport?)
}

/// Result of a quick (4-QR) calibration.
public struct QuickCalibrationResult: Sendable, Equatable {
    public var success: Bool
    /// Mean displacement (camera px) of the screen between the stored and the new homography.
    public var shiftPx: Double?
    public var homography: Homography?
    public var coverage: Double?
    public var touchesFrameEdge: Bool
}

/// Static information the session needs to build a profile.
public struct CalibrationContext: Sendable {
    public var hostId: String
    public var displayId: String
    public var diagonalInch: Double?
    public var orientation: String
    public var videoRotationAngle: Double
    public init(hostId: String, displayId: String, diagonalInch: Double?, orientation: String, videoRotationAngle: Double) {
        self.hostId = hostId
        self.displayId = displayId
        self.diagonalInch = diagonalInch
        self.orientation = orientation
        self.videoRotationAngle = videoRotationAngle
    }
}

// MARK: - Session

/// Drives the whole calibration sequence (spec §4.1 + docs/AUTOFRAME.md):
/// frame → focus → exposure → qr → dots ×3 → fit (RANSAC + LM + optional grid) → crosses → done.
/// Pure orchestration over abstract collaborators, so it runs on Linux against a simulated rig.
public struct CalibrationSession: Sendable {
    public var config: TouchConfig
    public var context: CalibrationContext
    public var display: any CalibrationDisplay
    public var frames: any CalibrationFrameSource
    public var qrReader: any QRCodeReader
    public var autoFrameCamera: (any AutoFrameCamera)?
    public var focusCamera: (any FocusCamera)?
    public var exposure: (any ExposureControl)?
    public var crossTaps: (any CrossTapSource)?
    public var dotRounds = 3
    public var crossTimeout: Duration = .seconds(8)
    public var fovRatio = 2.0
    /// Seed for RANSAC (deterministic results).
    public var ransacSeed: UInt64 = 0x7476_746F_7563_68
    /// Thumbnail downscale factor for the drift reference.
    public var thumbnailScale = 8

    public init(config: TouchConfig, context: CalibrationContext, display: any CalibrationDisplay,
                frames: any CalibrationFrameSource, qrReader: any QRCodeReader,
                autoFrameCamera: (any AutoFrameCamera)? = nil, focusCamera: (any FocusCamera)? = nil,
                exposure: (any ExposureControl)? = nil, crossTaps: (any CrossTapSource)? = nil) {
        self.config = config
        self.context = context
        self.display = display
        self.frames = frames
        self.qrReader = qrReader
        self.autoFrameCamera = autoFrameCamera
        self.focusCamera = focusCamera
        self.exposure = exposure
        self.crossTaps = crossTaps
    }

    /// A fresh 8-hex-digit nonce for one calibration run.
    public static func makeNonce<G: RandomNumberGenerator>(using rng: inout G) -> String {
        String(format: "%08x", UInt32(truncatingIfNeeded: rng.next()))
    }

    // MARK: Full calibration

    public func runFull(nonce: String, keepFraming: Bool = false,
                        progress: @Sendable (CalibrationProgress) -> Void = { _ in }) async -> CalibrationOutcome {
        let t0 = frames.nowUs()
        var sharpness: Double?
        var framing: AutoFrameDecision?
        do {
            progress(.init(step: .starting, fraction: 0))
            try await display.begin(mode: .full)

            // 1. Auto-framing on the "frame" pattern.
            if config.autoframeEnabled, !keepFraming, let cam = autoFrameCamera {
                progress(.init(step: .framing(iteration: 1), fraction: 0.05))
                _ = try await display.show(CalibShow(pattern: .frame, nonce: nonce, qrSize: CalibrationPattern.qrSize))
                let loop = AutoFrameLoop(framer: AutoFramer(config: config, fovRatio: fovRatio))
                switch try await loop.run(camera: QRQuadCamera(base: cam, session: self, nonce: nonce)) {
                case .framed(let d): framing = d
                case .tooClose(let d):
                    framing = d
                    return await fail(.tooClose, report: report(t0, 0, 0, sharpness, framing, false, 0))
                case .screenNotFound:
                    return await fail(.outOfFrame, report: report(t0, 0, 0, sharpness, framing, false, 0))
                }
            } else if focusCamera != nil || exposure != nil {
                _ = try await display.show(CalibShow(pattern: .frame, nonce: nonce, qrSize: CalibrationPattern.qrSize))
            }

            // 2. Coarse homography from the QR codes (also gives the focus/exposure point).
            progress(.init(step: .qr, fraction: 0.25))
            var coarse = try await detectQR(nonce: nonce, pattern: framing == nil && focusCamera == nil && exposure == nil ? .qr : .frame)
            guard var qr = coarse else {
                return await fail(.outOfFrame, report: report(t0, 0, 0, sharpness, framing, false, 0))
            }
            let firstFrame = try await frames.frame(capturedAfterUs: frames.nowUs())
            let size = Point2(Double(firstFrame.image.width), Double(firstFrame.image.height))
            let quadPx = CalibrationQRCorners.screenQuad(qr.homography, widthPx: Double(qr.displayWidthPx),
                                                         heightPx: Double(qr.displayHeightPx))
            let centroidNorm = quadPx.map { Point2($0.centroid.x / size.x, $0.centroid.y / size.y) } ?? Point2(0.5, 0.5)

            // 3. Focus.
            if let fc = focusCamera {
                progress(.init(step: .focusing, fraction: 0.32))
                let outcome = try await FocusProcedure(minSharpness: config.autoframeMinSharpness)
                    .run(camera: QuadSharpnessCamera(base: fc, session: self, quad: quadPx), focusPoint: centroidNorm)
                sharpness = outcome.sharpness
            } else if let q = quadPx {
                sharpness = SharpnessMetric.varianceOfLaplacian(firstFrame.image, roi: q)
            }

            // 4. Exposure + WB lock.
            if let ex = exposure {
                progress(.init(step: .exposure, fraction: 0.38))
                try await ex.meterAndLock(at: centroidNorm)
            }

            // Re-read the QR codes after focus/exposure changes for a cleaner coarse estimate.
            if focusCamera != nil || exposure != nil {
                coarse = try await detectQR(nonce: nonce, pattern: .qr)
                if let c = coarse { qr = c }
            }

            // 5. Dots, on/off × rounds.
            let W = Double(qr.displayWidthPx), H = Double(qr.displayHeightPx)
            let dotsN = CalibrationPattern.dotPoints
            let dotsPx = dotsN.map { Point2($0.x * W, $0.y * H) }
            let predicted = dotsPx.map { qr.homography.apply($0) }
            let dotDiameterCam = (qr.homography.localScale(at: Point2(W / 2, H / 2)) ?? 1) * CalibrationPattern.dotDiameter * W
            var rounds: [DotDetectionResult] = []
            var offFrame: CalibrationFrame?
            let wire = dotsN.map { NormalizedPoint(x: $0.x, y: $0.y) }
            for r in 1...max(1, dotRounds) {
                progress(.init(step: .dots(round: r, of: dotRounds), fraction: 0.4 + 0.35 * Double(r - 1) / Double(dotRounds)))
                _ = try await display.show(CalibShow(pattern: .dots, round: r, on: true, nonce: nonce, points: wire,
                                                     dotDiameter: CalibrationPattern.dotDiameter))
                let on = try await frames.frame(capturedAfterUs: frames.nowUs())
                _ = try await display.show(CalibShow(pattern: .dots, round: r, on: false, nonce: nonce, points: wire,
                                                     dotDiameter: CalibrationPattern.dotDiameter))
                let off = try await frames.frame(capturedAfterUs: frames.nowUs())
                offFrame = off
                rounds.append(DotDetector().detect(on: on.image, off: off.image, predicted: predicted,
                                                   expectedDiameterPx: dotDiameterCam))
            }
            let merged = DotDetector.merge(rounds: rounds, count: dotsN.count)

            // 6. Fit.
            progress(.init(step: .fitting, fraction: 0.78))
            let pairs = merged.enumerated().compactMap { i, p in p.map { (dotsPx[i], $0) } }
            var rng = SeededGenerator(seed: ransacSeed)
            var final: Homography?
            var inlierIdx: [Int] = []
            if pairs.count >= 4,
               let ransac = HomographyRANSAC.estimate(from: pairs.map(\.0), to: pairs.map(\.1),
                                                      threshold: config.calibRansacThresholdPx, using: &rng) {
                inlierIdx = ransac.inliers
                let src = inlierIdx.map { pairs[$0].0 }, dst = inlierIdx.map { pairs[$0].1 }
                final = LevenbergMarquardt.refine(ransac.homography, from: src, to: dst)
            }
            let rms: Double
            if let h = final {
                rms = ReprojectionStats(homography: h, src: inlierIdx.map { pairs[$0].0 }, dst: inlierIdx.map { pairs[$0].1 }).rms
            } else {
                rms = .infinity
            }
            let verdict = CalibrationValidator(config: config).evaluate(
                dotsFound: inlierIdx.count, dotsTotal: dotsN.count, rmsPx: rms, detection: rounds.last, sharpness: sharpness)
            guard verdict.ok, let homography = final, let offFrame else {
                return await fail(verdict.reason ?? .other,
                                  report: report(t0, rms, inlierIdx.count, sharpness, framing, false, 0), rms: rms,
                                  dotsFound: inlierIdx.count)
            }

            // 7. Optional residual grid.
            var camResiduals = [Point2?](repeating: nil, count: dotsN.count)
            var scrResiduals = [Point2?](repeating: nil, count: dotsN.count)
            let inlierSet = Set(inlierIdx.map { pairs[$0].0 })
            guard let inv = homography.inverse else {
                return await fail(.other, report: report(t0, rms, inlierIdx.count, sharpness, framing, false, 0))
            }
            for (i, p) in merged.enumerated() {
                guard let obs = p, inlierSet.contains(dotsPx[i]), let proj = homography.apply(dotsPx[i]),
                      let back = inv.apply(obs) else { continue }
                camResiduals[i] = obs - proj
                scrResiduals[i] = Point2(dotsN[i].x - back.x / W, dotsN[i].y - back.y / H)
            }
            var grid: CorrectionGrid?
            if CorrectionGrid.residualsAreSystematic(camResiduals, columns: CalibrationPattern.dotColumns,
                                                     rows: CalibrationPattern.dotRows) {
                grid = CorrectionGrid(xs: CalibrationPattern.dotXs, ys: CalibrationPattern.dotYs, residuals: scrResiduals)
            }
            guard let mapper = ScreenMapper(screenToCamera: homography, displayWidthPx: W, displayHeightPx: H,
                                            correctionGrid: grid) else {
                return await fail(.other, report: report(t0, rms, inlierIdx.count, sharpness, framing, grid != nil, 0))
            }

            // 8. Test crosses → touch offset table.
            var offsetTable: TouchOffsetTable?
            var crosses = 0
            if let taps = crossTaps {
                var measured: [Point2?] = []
                for (i, target) in TouchOffsetTable.crossPoints.enumerated() {
                    progress(.init(step: .crosses(index: i + 1, of: 5), fraction: 0.82 + 0.03 * Double(i), rmsPx: rms,
                                   dotsFound: inlierIdx.count))
                    _ = try await display.show(CalibShow(pattern: .crosses, nonce: nonce,
                                                         points: [NormalizedPoint(x: target.x, y: target.y)]))
                    let m = try await taps.waitForTap(target: target, mapper: mapper, timeout: crossTimeout)
                    // Ignore wild taps (> 8% of the screen away): those were not aimed at this cross.
                    if let m, m.distance(to: target) < 0.08 { measured.append(m); crosses += 1 } else { measured.append(nil) }
                }
                if crosses > 0 { offsetTable = TouchOffsetTable(measured: measured) }
            }

            // 9. Report, hide, build the profile.
            progress(.init(step: .saving, fraction: 0.97, rmsPx: rms, dotsFound: inlierIdx.count))
            try await display.report(CalibResult(ok: true, rmsPx: rms, dotsFound: inlierIdx.count, dotsTotal: dotsN.count,
                                                 reason: nil, message: nil))
            try await display.hide()
            let quad = mapper.screenQuad ?? Quad(topLeft: .zero, topRight: .zero, bottomRight: .zero, bottomLeft: .zero)
            let thumb = BorderRegistration.maskedThumbnail(offFrame.image, screenQuad: quad, scale: thumbnailScale)
            let borderMean = BorderRegistration.borderMean(thumb, screenQuadInThumb: quad.map { $0 / Double(thumbnailScale) }.expanded(by: 0.04))
            let optics = await exposure?.snapshot()
                ?? OpticsSnapshot(lens: framing?.lens ?? .ultraWide, zoomFactor: framing?.zoomFactor ?? 1)
            let profile = CalibrationProfile(
                hostId: context.hostId, displayId: context.displayId, displayWidthPx: Int(W), displayHeightPx: Int(H),
                diagonalInch: context.diagonalInch, cameraWidth: offFrame.image.width, cameraHeight: offFrame.image.height,
                orientation: context.orientation, videoRotationAngle: context.videoRotationAngle, optics: optics,
                screenToCamera: homography, correctionGrid: grid, touchOffset: offsetTable, screenQuad: quad,
                rmsPx: rms, dotsFound: inlierIdx.count, dotsTotal: dotsN.count,
                referenceThumbnail: thumb, referenceThumbnailScale: thumbnailScale, referenceBorderMean: borderMean)
            progress(.init(step: .done, fraction: 1, rmsPx: rms, dotsFound: inlierIdx.count))
            return .success(profile, report(t0, rms, inlierIdx.count, sharpness, framing, grid != nil, crosses))
        } catch {
            try? await display.hide()
            return .failure(reason: .other, hintKey: CalibrationValidator.hintKey(for: .other), report: nil)
        }
    }

    // MARK: Quick calibration

    /// 4-QR quick calibration (< 2 s): compares the new coarse homography with `profile`.
    public func runQuick(nonce: String, profile: CalibrationProfile) async -> QuickCalibrationResult {
        do {
            try await display.begin(mode: .quick)
            defer { Task { [display] in try? await display.hide() } }
            guard let qr = try await detectQR(nonce: nonce, pattern: .qr), qr.corners.count == 4 else {
                return QuickCalibrationResult(success: false, shiftPx: nil, homography: nil, coverage: nil, touchesFrameEdge: false)
            }
            let W = Double(profile.displayWidthPx), H = Double(profile.displayHeightPx)
            // Compare in display-pixel space of the stored profile (the Host may report another
            // resolution with the same aspect: scale the new homography accordingly).
            let sx = Double(qr.displayWidthPx) / W, sy = Double(qr.displayHeightPx) / H
            let scale = Homography([sx, 0, 0, 0, sy, 0, 0, 0, 1])
            let newH = qr.homography.composed(after: scale)
            let shift = Self.meanShift(profile.screenToCamera, newH, width: W, height: H)
            let quad = CalibrationQRCorners.screenQuad(newH, widthPx: W, heightPx: H)
            let camW = Double(profile.cameraWidth), camH = Double(profile.cameraHeight)
            let coverage = quad.map { $0.area / (camW * camH) }
            let edge = quad.map { q in
                q.corners.contains { $0.x < 2 || $0.y < 2 || $0.x > camW - 3 || $0.y > camH - 3 }
            } ?? true
            return QuickCalibrationResult(success: true, shiftPx: shift, homography: newH, coverage: coverage, touchesFrameEdge: edge)
        } catch {
            return QuickCalibrationResult(success: false, shiftPx: nil, homography: nil, coverage: nil, touchesFrameEdge: false)
        }
    }

    /// Mean distance in camera px between two screen→camera homographies over a 5×5 grid.
    public static func meanShift(_ a: Homography, _ b: Homography, width: Double, height: Double) -> Double {
        var s = 0.0, n = 0.0
        for j in 0..<5 {
            for i in 0..<5 {
                let p = Point2(width * Double(i) / 4, height * Double(j) / 4)
                if let pa = a.apply(p), let pb = b.apply(p) { s += pa.distance(to: pb); n += 1 }
            }
        }
        return n > 0 ? s / n : .infinity
    }

    // MARK: Helpers

    /// Shows `pattern` (qr or frame) and reads the codes from a fresh frame.
    func detectQR(nonce: String, pattern: CalibPattern) async throws -> CalibrationQRCorners.Result? {
        _ = try await display.show(CalibShow(pattern: pattern, nonce: nonce, qrSize: CalibrationPattern.qrSize))
        for _ in 0..<3 {
            let f = try await frames.frame(capturedAfterUs: frames.nowUs())
            let codes = try await qrReader.detectQRCodes(in: f.image)
            if let r = CalibrationQRCorners.correspondences(from: codes, nonce: nonce, qrSize: CalibrationPattern.qrSize),
               r.corners.count == 4 {
                return r
            }
        }
        // Accept a partial set on the last try (at least two codes give 8 correspondences).
        let f = try await frames.frame(capturedAfterUs: frames.nowUs())
        return CalibrationQRCorners.correspondences(from: try await qrReader.detectQRCodes(in: f.image), nonce: nonce,
                                                    qrSize: CalibrationPattern.qrSize)
    }

    private func fail(_ reason: CalibFailureReason, report: CalibrationReport?, rms: Double = 0, dotsFound: Int = 0) async -> CalibrationOutcome {
        let msg = CalibrationValidator.hintText(for: reason, vietnamese: true)
        try? await display.report(CalibResult(ok: false, rmsPx: rms.isFinite ? rms : 0, dotsFound: dotsFound,
                                              dotsTotal: CalibrationPattern.dotPoints.count, reason: reason, message: msg))
        try? await display.hide()
        return .failure(reason: reason, hintKey: CalibrationValidator.hintKey(for: reason), report: report)
    }

    private func report(_ t0: UInt64, _ rms: Double, _ found: Int, _ sharp: Double?, _ framing: AutoFrameDecision?,
                        _ grid: Bool, _ crosses: Int) -> CalibrationReport {
        CalibrationReport(rmsPx: rms, dotsFound: found, dotsTotal: CalibrationPattern.dotPoints.count, sharpness: sharp,
                          framing: framing, usedCorrectionGrid: grid, crossesMeasured: crosses,
                          durationS: Double(frames.nowUs() &- t0) / 1e6)
    }
}

/// Adapts an `AutoFrameCamera` so that `detectScreenQuad` reads the calibration QR codes.
struct QRQuadCamera: AutoFrameCamera {
    let base: any AutoFrameCamera
    let session: CalibrationSession
    let nonce: String

    func currentLens() async -> CameraLens { await base.currentLens() }
    func currentZoom() async -> Double { await base.currentZoom() }
    func availableLenses() async -> [LensCapability] { await base.availableLenses() }
    func apply(lens: CameraLens, zoom: Double) async throws { try await base.apply(lens: lens, zoom: zoom) }

    func detectScreenQuad() async throws -> Quad? {
        let f = try await session.frames.frame(capturedAfterUs: session.frames.nowUs())
        let codes = try await session.qrReader.detectQRCodes(in: f.image)
        guard let r = CalibrationQRCorners.correspondences(from: codes, nonce: nonce, qrSize: CalibrationPattern.qrSize),
              r.corners.count == 4,
              let q = CalibrationQRCorners.screenQuad(r.homography, widthPx: Double(r.displayWidthPx),
                                                      heightPx: Double(r.displayHeightPx)) else { return nil }
        let w = Double(f.image.width), h = Double(f.image.height)
        return q.map { Point2($0.x / w, $0.y / h) }
    }
}

/// Adapts a `FocusCamera` so sharpness is measured over the screen quad.
struct QuadSharpnessCamera: FocusCamera {
    let base: any FocusCamera
    let session: CalibrationSession
    let quad: Quad?

    func focusCapability() async -> (autoFocus: Bool, customLensPosition: Bool) { await base.focusCapability() }
    func autoFocus(at point: Point2) async throws -> Double { try await base.autoFocus(at: point) }
    func lockFocus(at lensPosition: Double) async throws { try await base.lockFocus(at: lensPosition) }
    func lockFocusAtCurrent() async throws -> Double? { try await base.lockFocusAtCurrent() }
    func measureSharpness() async throws -> Double {
        let f = try await session.frames.frame(capturedAfterUs: session.frames.nowUs())
        return SharpnessMetric.varianceOfLaplacian(f.image, roi: quad)
    }
}
