import Foundation
import TVTouchProtocol
@testable import CalibrationKit

/// A simulated phone camera looking at a TV that shows the Host's calibration patterns.
///
/// Optics: the screen projects to the *ultra-wide 1×* frame through `uwQuad` (normalized); a lens
/// switch to wide multiplies by `fovRatio` about the centre, digital zoom multiplies by `zoom`.
/// The rig implements every abstract collaborator of `CalibrationSession`.
final class SimulatedRig: CalibrationDisplay, CalibrationFrameSource, QRCodeReader, AutoFrameCamera, FocusCamera,
    ExposureControl, CrossTapSource, @unchecked Sendable {
    let camW = 640, camH = 360
    let displayW = 1920.0, displayH = 1080.0
    let fovRatio = 2.0
    var uwQuad: Quad
    var lens: CameraLens = .ultraWide
    var zoom = 1.0
    var lensPosition = 0.3
    let bestLensPosition = 0.47
    var pattern: CalibPattern = .black
    var dotsOn = false
    var points: [NormalizedPoint] = []
    var dotBrightness: UInt8 = 235
    var hiddenDots: Set<Int> = []
    /// Fingertip bias seen by "Vision" on the test crosses (camera px).
    var tapBias = Point2(0, 5)
    var clock: UInt64 = 1_000_000
    var shows: [CalibShow] = []
    var results: [CalibResult] = []
    var begun: [CalibrationMode] = []
    var hidden = 0
    var exposureLocked = false
    let lock = SimpleLock()
    var rng = SeededGenerator(seed: 77)

    init(uwQuad: Quad) { self.uwQuad = uwQuad }

    // MARK: Optics

    func outputQuadNormalized() -> Quad {
        let c = Point2(0.5, 0.5)
        let k = zoom * (lens == .ultraWide ? 1 : fovRatio)
        return uwQuad.map { c + ($0 - c) * k }
    }

    /// True screen(px) → camera(px) homography for the current optics.
    func trueHomography() -> Homography {
        let q = outputQuadNormalized()
        let src = [Point2(0, 0), Point2(displayW, 0), Point2(displayW, displayH), Point2(0, displayH)]
        let dst = q.corners.map { Point2($0.x * Double(camW), $0.y * Double(camH)) }
        return Homography.dlt(from: src, to: dst)!
    }

    var blurRadius: Int {
        lens == .ultraWide ? 0 : Int((abs(lensPosition - bestLensPosition) * 40).rounded())
    }

    // MARK: Rendering

    func render() -> GrayImage {
        var img = GrayImage(width: camW, height: camH)
        // Wall with texture (border region).
        for y in 0..<camH { for x in 0..<camW { img[x, y] = UInt8(70 + ((x / 6 + y / 9) % 5) * 6) } }
        let H = trueHomography()
        guard let inv = H.inverse else { return img }
        let bb = Quad(outputQuadNormalized().corners.map { Point2($0.x * Double(camW), $0.y * Double(camH)) }).boundingBox
        let x0 = max(0, Int(bb.minX)), x1 = min(camW - 1, Int(bb.maxX) + 1)
        let y0 = max(0, Int(bb.minY)), y1 = min(camH - 1, Int(bb.maxY) + 1)
        if x0 <= x1 && y0 <= y1 {
            for y in y0...y1 { for x in x0...x1 {
                guard let s = inv.apply(Point2(Double(x), Double(y))), s.x >= 0, s.y >= 0, s.x < displayW, s.y < displayH else { continue }
                img[x, y] = screenValue(s)
            } }
        }
        // Anti-aliased dots (4×4 supersampling inside each dot's bounding box).
        if pattern == .dots && dotsOn {
            let r = 0.01 * displayW
            for (i, p) in points.enumerated() where !hiddenDots.contains(i) {
                let c = Point2(p.x * displayW, p.y * displayH)
                let corners = [c + Point2(-r, -r), c + Point2(r, -r), c + Point2(r, r), c + Point2(-r, r)].compactMap(H.apply)
                let b = Quad(corners).boundingBox
                for y in max(0, Int(b.minY) - 1)...min(camH - 1, Int(b.maxY) + 1) {
                    for x in max(0, Int(b.minX) - 1)...min(camW - 1, Int(b.maxX) + 1) {
                        var hit = 0
                        for sy in 0..<4 { for sx in 0..<4 {
                            if let s = inv.apply(Point2(Double(x) - 0.375 + Double(sx) * 0.25, Double(y) - 0.375 + Double(sy) * 0.25)),
                               s.distance(to: c) <= r { hit += 1 }
                        } }
                        if hit > 0 {
                            let base = Double(img[x, y])
                            img[x, y] = UInt8(base + (Double(dotBrightness) - base) * Double(hit) / 16)
                        }
                    }
                }
            }
        }
        return blur(img, radius: blurRadius)
    }

    private func screenValue(_ s: Point2) -> UInt8 {
        switch pattern {
        case .qr, .frame:
            // QR squares as white with a checker texture; frame adds a checker border.
            let g = CalibQRGeometry(widthPx: displayW, heightPx: displayH)
            for c in ScreenCorner.allCases {
                let o = g.origin(of: c)
                if s.x >= o.x && s.x < o.x + g.side && s.y >= o.y && s.y < o.y + g.side {
                    return (Int((s.x - o.x) / 12) + Int((s.y - o.y) / 12)) % 2 == 0 ? 230 : 25
                }
            }
            if pattern == .frame {
                let m = 0.02 * displayH
                if s.x < m || s.y < m || s.x > displayW - m || s.y > displayH - m {
                    return (Int(s.x / 20) + Int(s.y / 20)) % 2 == 0 ? 230 : 25
                }
            }
            return 15
        default:
            return 15
        }
    }

    private func blur(_ img: GrayImage, radius: Int) -> GrayImage {
        guard radius > 0 else { return img }
        var tmp = img, out = img
        for y in 0..<img.height { for x in 0..<img.width {
            var s = 0, n = 0
            for dx in -radius...radius { let xx = x + dx; if xx >= 0 && xx < img.width { s += Int(img[xx, y]); n += 1 } }
            tmp[x, y] = UInt8(s / n)
        } }
        for y in 0..<img.height { for x in 0..<img.width {
            var s = 0, n = 0
            for dy in -radius...radius { let yy = y + dy; if yy >= 0 && yy < img.height { s += Int(tmp[x, yy]); n += 1 } }
            out[x, y] = UInt8(s / n)
        } }
        return out
    }

    // MARK: CalibrationDisplay

    func begin(mode: CalibrationMode) async throws { lock.withLock { begun.append(mode) } }

    func show(_ request: CalibShow) async throws -> CalibShown {
        lock.withLock {
            shows.append(request)
            pattern = request.pattern
            dotsOn = request.on ?? false
            points = request.points ?? []
            clock += 30_000
        }
        return CalibShown(requestId: shows.count, shownAt: 0, pattern: request.pattern, widthPx: Int(displayW), heightPx: Int(displayH))
    }

    func hide() async throws { lock.withLock { hidden += 1; pattern = .black } }
    func report(_ result: CalibResult) async throws { lock.withLock { results.append(result) } }

    // MARK: CalibrationFrameSource

    func frame(capturedAfterUs timeUs: UInt64) async throws -> CalibrationFrame {
        let t = lock.withLock { () -> UInt64 in clock = max(clock, timeUs) + 16_667; return clock }
        return CalibrationFrame(image: lock.withLock { render() }, timestampUs: t)
    }

    func nowUs() -> UInt64 { lock.withLock { clock } }

    // MARK: QRCodeReader — returns the true corners (+ small noise) of codes fully in frame.

    func detectQRCodes(in image: GrayImage) async throws -> [DetectedQRCode] {
        lock.withLock {
            guard pattern == .qr || pattern == .frame, let nonce = shows.last?.nonce else { return [] }
            let H = trueHomography()
            let g = CalibQRGeometry(widthPx: displayW, heightPx: displayH)
            return ScreenCorner.allCases.compactMap { c in
                let pts = g.corners(of: c).compactMap { H.apply(Point2($0.x, $0.y)) }
                guard pts.count == 4, pts.allSatisfy({ $0.x >= 0 && $0.y >= 0 && $0.x < Double(camW) && $0.y < Double(camH) }) else { return nil }
                let noisy = pts.map { $0 + Point2(Double(rng.next() % 100) / 100 * 0.6 - 0.3, Double(rng.next() % 100) / 100 * 0.6 - 0.3) }
                return DetectedQRCode(payload: CalibQRPayload(corner: c, widthPx: Int(displayW), heightPx: Int(displayH), nonce: nonce).string,
                                      corners: noisy)
            }
        }
    }

    // MARK: AutoFrameCamera

    func currentLens() async -> CameraLens { lock.withLock { lens } }
    func currentZoom() async -> Double { lock.withLock { zoom } }
    func availableLenses() async -> [LensCapability] {
        [LensCapability(lens: .ultraWide, upscaleThreshold: 1.6, maxZoomFactor: 10, supportsAutoFocus: false, supportsCustomLensPosition: false),
         LensCapability(lens: .wide, upscaleThreshold: 1.9, maxZoomFactor: 10, supportsAutoFocus: true, supportsCustomLensPosition: true)]
    }
    func apply(lens l: CameraLens, zoom z: Double) async throws { lock.withLock { lens = l; zoom = z } }
    func detectScreenQuad() async throws -> Quad? { nil } // replaced by QRQuadCamera in the session

    // MARK: FocusCamera

    func focusCapability() async -> (autoFocus: Bool, customLensPosition: Bool) {
        lock.withLock { lens == .ultraWide ? (false, false) : (true, true) }
    }
    func autoFocus(at point: Point2) async throws -> Double {
        lock.withLock { lensPosition = bestLensPosition + 0.03; return lensPosition }
    }
    func lockFocus(at p: Double) async throws { lock.withLock { lensPosition = p } }
    func lockFocusAtCurrent() async throws -> Double? { lock.withLock { lensPosition } }
    func measureSharpness() async throws -> Double { 0 } // replaced by QuadSharpnessCamera

    // MARK: ExposureControl

    func meterAndLock(at point: Point2) async throws { lock.withLock { exposureLocked = true } }
    func snapshot() async -> OpticsSnapshot {
        lock.withLock { OpticsSnapshot(lens: lens, zoomFactor: zoom, lensPosition: lens == .ultraWide ? nil : lensPosition,
                                       exposureDurationS: 1.0 / 120, iso: 400, wbGains: WhiteBalanceGains(red: 2, green: 1, blue: 1.8)) }
    }

    // MARK: CrossTapSource

    func waitForTap(target: Point2, mapper: ScreenMapper, timeout: Duration) async throws -> Point2? {
        let H = lock.withLock { trueHomography() }
        guard let cam = H.apply(Point2(target.x * displayW, target.y * displayH)) else { return nil }
        return mapper.toScreen(cam + tapBias)
    }
}
