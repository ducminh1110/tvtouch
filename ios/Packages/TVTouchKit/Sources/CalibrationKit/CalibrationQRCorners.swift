import Foundation
import TVTouchProtocol

/// A QR code found in a camera frame (from Vision's `VNBarcodeObservation` on device).
public struct DetectedQRCode: Sendable, Hashable {
    public var payload: String
    /// Corners in camera pixels (top-left origin) in the order reported by the detector:
    /// the code's top-left, top-right, bottom-right, bottom-left.
    public var corners: [Point2]

    public init(payload: String, corners: [Point2]) {
        precondition(corners.count == 4)
        self.payload = payload
        self.corners = corners
    }

    public var center: Point2 { corners.reduce(.zero, +) / 4 }
}

/// Converts the four calibration QR codes into 16 screen ↔ camera correspondences
/// (spec §4.1 step 3) and a coarse homography.
public enum CalibrationQRCorners {
    public struct Result: Sendable {
        /// Display pixels of each correspondence.
        public var screen: [Point2]
        /// Camera pixels of each correspondence.
        public var camera: [Point2]
        /// Codes used (corner labels).
        public var corners: [ScreenCorner]
        public var displayWidthPx: Int
        public var displayHeightPx: Int
        /// Coarse screen(px) → camera(px) homography (DLT, Hartley-normalized).
        public var homography: Homography
    }

    /// - Parameters:
    ///   - codes: everything the barcode detector returned (foreign codes are ignored).
    ///   - nonce: the calibration run's nonce; codes with another nonce are ignored.
    ///   - qrSize: `calib_show.qrSize` (fraction of display height).
    public static func correspondences(from codes: [DetectedQRCode], nonce: String?,
                                       qrSize: Double = CalibQRGeometry.defaultQRSize) -> Result? {
        var byCorner: [ScreenCorner: (CalibQRPayload, DetectedQRCode)] = [:]
        for c in codes {
            guard let p = CalibQRPayload.parse(c.payload) else { continue }
            if let nonce, p.nonce != nonce { continue }
            byCorner[p.corner] = (p, c)
        }
        guard byCorner.count >= 2, let first = byCorner.values.first?.0 else { return nil }
        let geo = CalibQRGeometry(widthPx: Double(first.widthPx), heightPx: Double(first.heightPx), qrSize: qrSize)
        let used = ScreenCorner.allCases.filter { byCorner[$0] != nil }

        // With all four codes, a centre-to-centre homography predicts where each code's corners
        // must be, which makes the corner assignment independent of the detector's notion of a
        // code's "top-left" (robust to any in-plane rotation of the phone).
        var centerH: Homography?
        if used.count == 4 {
            let src = used.map { c -> Point2 in let p = geo.center(of: c); return Point2(p.x, p.y) }
            let dst = used.map { byCorner[$0]!.1.center }
            centerH = Homography.dlt(from: src, to: dst)
        }

        var screen: [Point2] = [], camera: [Point2] = []
        for corner in used {
            let det = byCorner[corner]!.1
            let scr = geo.corners(of: corner).map { Point2($0.x, $0.y) }
            var cam = det.corners
            if let h = centerH {
                let pred = scr.compactMap(h.apply)
                if pred.count == 4 { cam = bestCyclicAssignment(detected: det.corners, predicted: pred) }
            }
            screen += scr
            camera += cam
        }
        guard screen.count >= 8, let H = Homography.dlt(from: screen, to: camera) else { return nil }
        return Result(screen: screen, camera: camera, corners: used, displayWidthPx: first.widthPx,
                      displayHeightPx: first.heightPx, homography: H)
    }

    /// Reorders `detected` (one of the 8 cyclic/reversed orders) to best match `predicted`.
    static func bestCyclicAssignment(detected: [Point2], predicted: [Point2]) -> [Point2] {
        var best = detected
        var bestCost = Double.infinity
        for reversed in [false, true] {
            let base = reversed ? Array(detected.reversed()) : detected
            for shift in 0..<4 {
                let cand = (0..<4).map { base[($0 + shift) % 4] }
                let cost = zip(cand, predicted).reduce(0) { $0 + $1.0.distance(to: $1.1) }
                if cost < bestCost { bestCost = cost; best = cand }
            }
        }
        return best
    }

    /// The screen quad (camera px) from a screen→camera homography and the display size.
    public static func screenQuad(_ h: Homography, widthPx: Double, heightPx: Double) -> Quad? {
        guard let a = h.apply(Point2(0, 0)), let b = h.apply(Point2(widthPx, 0)),
              let c = h.apply(Point2(widthPx, heightPx)), let d = h.apply(Point2(0, heightPx)) else { return nil }
        return Quad(topLeft: a, topRight: b, bottomRight: c, bottomLeft: d)
    }
}
