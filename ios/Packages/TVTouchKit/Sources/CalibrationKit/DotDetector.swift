import Foundation

/// One detected calibration dot.
public struct DotObservation: Sendable, Hashable, Codable {
    /// Index into the expected dot list.
    public var index: Int
    /// Sub-pixel centroid in camera pixels.
    public var camera: Point2
    /// Peak on−off difference (0…255).
    public var peak: Double
    /// Pixels in the connected component.
    public var area: Int
}

/// Result of one on/off round.
public struct DotDetectionResult: Sendable {
    public var observations: [DotObservation]
    /// Indices whose predicted position lies outside the image (or within `border` px of it).
    public var predictedOutOfFrame: [Int]
    /// Indices inside the frame where no blob exceeded the contrast threshold.
    public var lowContrast: [Int]
    /// Median peak contrast of found dots (0 when none).
    public var medianPeak: Double
    /// Mean luma of the `off` frame inside the search windows (ambient light / screen black level).
    public var meanOffLuma: Double
    /// Mean component area of found dots relative to the expected disc area (≫ 1 ⇒ blurry).
    public var meanAreaRatio: Double
}

/// Finds the dot grid by differencing an "on" frame against an "off" frame (spec §4.1 step 4):
/// threshold the difference, take the connected component around the brightest pixel near each
/// dot's predicted position (from the coarse QR homography), and compute an intensity-weighted
/// sub-pixel centroid.
public struct DotDetector: Sendable {
    /// Minimum on−off contrast (8-bit) for a dot to count.
    public var minContrast: Double = 18
    /// Pixels kept from the frame border.
    public var border: Double = 2
    /// Search window radius as a fraction of the distance to the nearest neighbouring dot.
    public var windowFraction: Double = 0.45

    public init() {}

    /// - Parameters:
    ///   - predicted: predicted camera-pixel position of each expected dot.
    ///   - expectedDiameterPx: expected dot diameter in camera pixels (for the blur metric).
    public func detect<A: LumaPlane, B: LumaPlane>(on: A, off: B, predicted: [Point2?], expectedDiameterPx: Double) -> DotDetectionResult {
        precondition(on.width == off.width && on.height == off.height, "on/off frames differ in size")
        let w = on.width, h = on.height
        let bprOn = on.bytesPerRow, bprOff = off.bytesPerRow
        var obs: [DotObservation] = []
        var outOfFrame: [Int] = []
        var lowContrast: [Int] = []
        var offSum = 0.0, offCount = 0.0
        var areaRatios: [Double] = []
        let valid = predicted.compactMap { $0 }
        let expectedArea = max(1.0, Double.pi * expectedDiameterPx * expectedDiameterPx / 4)

        on.withLumaBytes { onB in
            off.withLumaBytes { offB in
                // Scratch buffers reused across dots.
                var mask = [Bool]()
                var stack = [Int]()
                for (idx, maybeP) in predicted.enumerated() {
                    guard let p = maybeP else { outOfFrame.append(idx); continue }
                    if p.x < border || p.y < border || p.x > Double(w - 1) - border || p.y > Double(h - 1) - border {
                        outOfFrame.append(idx)
                        continue
                    }
                    // Window radius from the nearest neighbour.
                    var nn = Double.infinity
                    for q in valid where q != p { nn = min(nn, q.distance(to: p)) }
                    let r = max(4.0, min(nn.isFinite ? nn * windowFraction : 40, max(40, expectedDiameterPx * 3)))
                    let x0 = max(0, Int(p.x - r)), x1 = min(w - 1, Int(p.x + r))
                    let y0 = max(0, Int(p.y - r)), y1 = min(h - 1, Int(p.y + r))
                    let ww = x1 - x0 + 1, wh = y1 - y0 + 1
                    guard ww > 2, wh > 2 else { outOfFrame.append(idx); continue }

                    // Peak of the difference image within the window.
                    var peak = 0, px = 0, py = 0
                    for y in y0...y1 {
                        for x in x0...x1 {
                            let off = Int(offB[y * bprOff + x])
                            offSum += Double(off)
                            offCount += 1
                            let d = Int(onB[y * bprOn + x]) - off
                            if d > peak { peak = d; px = x; py = y }
                        }
                    }
                    guard Double(peak) >= minContrast else { lowContrast.append(idx); continue }
                    let t = max(minContrast / 2, Double(peak) * 0.5)

                    // Flood fill (4-connectivity) from the peak over pixels ≥ t.
                    mask.removeAll(keepingCapacity: true)
                    mask.append(contentsOf: repeatElement(false, count: ww * wh))
                    stack.removeAll(keepingCapacity: true)
                    stack.append((py - y0) * ww + (px - x0))
                    mask[(py - y0) * ww + (px - x0)] = true
                    var sw = 0.0, sx = 0.0, sy = 0.0
                    var area = 0
                    while let k = stack.popLast() {
                        let lx = k % ww, ly = k / ww
                        let gx = lx + x0, gy = ly + y0
                        let d = Double(Int(onB[gy * bprOn + gx]) - Int(offB[gy * bprOff + gx]))
                        let wgt = d - t + 1
                        sw += wgt
                        sx += wgt * Double(gx)
                        sy += wgt * Double(gy)
                        area += 1
                        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                            let nx = lx + dx, ny = ly + dy
                            guard nx >= 0, ny >= 0, nx < ww, ny < wh else { continue }
                            let nk = ny * ww + nx
                            if mask[nk] { continue }
                            let gnx = nx + x0, gny = ny + y0
                            let nd = Double(Int(onB[gny * bprOn + gnx]) - Int(offB[gny * bprOff + gnx]))
                            if nd >= t {
                                mask[nk] = true
                                stack.append(nk)
                            }
                        }
                    }
                    guard sw > 0 else { lowContrast.append(idx); continue }
                    obs.append(DotObservation(index: idx, camera: Point2(sx / sw, sy / sw), peak: Double(peak), area: area))
                    areaRatios.append(Double(area) / expectedArea)
                }
            }
        }
        let peaks = obs.map(\.peak).sorted()
        return DotDetectionResult(
            observations: obs, predictedOutOfFrame: outOfFrame, lowContrast: lowContrast,
            medianPeak: peaks.isEmpty ? 0 : peaks[peaks.count / 2],
            meanOffLuma: offCount > 0 ? offSum / offCount : 0,
            meanAreaRatio: areaRatios.isEmpty ? 0 : areaRatios.reduce(0, +) / Double(areaRatios.count))
    }

    /// Merges several rounds: a dot's position is the mean over rounds where it was found,
    /// after dropping samples more than `maxSpreadPx` from the per-dot median.
    public static func merge(rounds: [DotDetectionResult], count: Int, maxSpreadPx: Double = 1.5) -> [Point2?] {
        (0..<count).map { idx in
            let pts = rounds.compactMap { r in r.observations.first(where: { $0.index == idx })?.camera }
            guard !pts.isEmpty else { return nil }
            let mx = pts.map(\.x).sorted()[pts.count / 2], my = pts.map(\.y).sorted()[pts.count / 2]
            let med = Point2(mx, my)
            let kept = pts.filter { $0.distance(to: med) <= maxSpreadPx }
            let use = kept.isEmpty ? [med] : kept
            return use.reduce(.zero, +) / Double(use.count)
        }
    }
}

/// Standard calibration pattern geometry (spec §4.1 step 4: 6×4 = 24 dots).
public enum CalibrationPattern {
    public static let dotColumns = 6
    public static let dotRows = 4
    public static let dotDiameter = 0.02
    public static let qrSize = 0.12

    /// Dot column/row coordinates (normalized). The dots are shown alone (no QR codes), inset
    /// 5% / 8% from the edges so they stay clear of the bezel: x ∈ [0.05, 0.95], y ∈ [0.08, 0.92].
    public static let dotXs: [Double] = (0..<dotColumns).map { 0.05 + 0.90 * Double($0) / Double(dotColumns - 1) }
    public static let dotYs: [Double] = (0..<dotRows).map { 0.08 + 0.84 * Double($0) / Double(dotRows - 1) }

    /// The 24 dot centres, row-major.
    public static var dotPoints: [Point2] {
        dotYs.flatMap { y in dotXs.map { Point2($0, y) } }
    }
}
