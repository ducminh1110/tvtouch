import Foundation
import CalibrationKit

/// A finger to draw in a synthetic camera frame.
public struct SyntheticFinger: Sendable, Hashable {
    /// Fingertip (lowest point of the finger) in camera px.
    public var tip: Point2
    /// Finger width in px.
    public var widthPx: Double
    /// Visible finger length in px (drawn upwards from the tip).
    public var lengthPx: Double
    /// Horizontal lean: x change per px going up the finger.
    public var lean: Double
    /// Gap between the tip and its mirror image in px; nil draws no reflection.
    public var reflectionGapPx: Double?
    /// Skin brightness at the finger's centre line.
    public var brightness: Double
    /// Draw a near-saturated laser spot at the tip (detector B).
    public var laserSpot: Bool

    public init(tip: Point2, widthPx: Double = 12, lengthPx: Double = 70, lean: Double = 0.15,
                reflectionGapPx: Double? = 0, brightness: Double = 175, laserSpot: Bool = false) {
        self.tip = tip
        self.widthPx = widthPx
        self.lengthPx = lengthPx
        self.lean = lean
        self.reflectionGapPx = reflectionGapPx
        self.brightness = brightness
        self.laserSpot = laserSpot
    }

    /// The DIP joint position a hand-pose model would report (≈ one finger width up the axis).
    public var dip: Point2 {
        let u = axis
        return tip + u * (widthPx * 1.6)
    }

    /// Unit vector from the tip up along the finger (image coordinates, y down).
    public var axis: Point2 {
        let v = Point2(lean, -1)
        return v / v.length
    }

    /// Finger intensity at `p`, or nil outside the finger. Capsule with cylinder shading and a
    /// brighter nail near the tip so the patch has texture.
    func intensity(at p: Point2) -> Double? {
        let r = widthPx / 2
        let u = axis
        let c0 = tip + u * r
        let d = p - c0
        let along = d.dot(u)
        let clampedAlong = min(max(along, 0), lengthPx)
        let closest = c0 + u * clampedAlong
        let dist = p.distance(to: closest)
        guard dist <= r + 0.5 else { return nil }
        let perp = d.cross(u)
        let k = min(1, abs(perp) / r)
        var v = brightness - 55 * k * k
        if along > -r * 0.4, along < r * 2.0, abs(perp) < r * 0.55 { v += 30 }
        // Knuckle crease for vertical texture.
        if abs(along - r * 3.2) < 1.2 { v -= 35 }
        // Soft edge (anti-aliasing).
        let edge = min(1, max(0, r + 0.5 - dist))
        return v * edge
    }
}

/// Renders synthetic grayscale camera frames of a TV seen by the Sensor: a dark glossy (or matte)
/// screen inside `screenQuad`, fingers and their mirror images. Deterministic (hash noise).
public struct SyntheticCameraScene: Sendable {
    public var width: Int
    public var height: Int
    public var screenQuad: Quad
    public var glossy: Bool
    /// Fraction of the finger's brightness seen in the mirror image.
    public var reflectivity: Double
    public var screenLevel: Double
    public var wallLevel: Double
    public var noiseAmplitude: Double

    public init(width: Int = 640, height: Int = 360, screenQuad: Quad, glossy: Bool = true,
                reflectivity: Double = 0.55, screenLevel: Double = 38, wallLevel: Double = 95, noiseAmplitude: Double = 3) {
        self.width = width
        self.height = height
        self.screenQuad = screenQuad
        self.glossy = glossy
        self.reflectivity = reflectivity
        self.screenLevel = screenLevel
        self.wallLevel = wallLevel
        self.noiseAmplitude = noiseAmplitude
    }

    @inline(__always)
    static func noise(_ x: Int, _ y: Int, _ seed: UInt64) -> Double {
        var h = UInt64(truncatingIfNeeded: x &* 73_856_093) ^ UInt64(truncatingIfNeeded: y &* 19_349_663) ^ (seed &* 83_492_791)
        h ^= h >> 33
        h = h &* 0xff51afd7ed558ccd
        h ^= h >> 33
        return Double(h & 0xffff) / 65535.0 * 2 - 1
    }

    /// Renders one frame.
    public func render(fingers: [SyntheticFinger], seed: UInt64 = 0) -> GrayImage {
        var img = GrayImage(width: width, height: height)
        let box = screenQuad.boundingBox
        img.pixels.withUnsafeMutableBufferPointer { px in
            for y in 0..<height {
                for x in 0..<width {
                    let p = Point2(Double(x), Double(y))
                    let onScreen = p.x >= box.minX && p.x <= box.maxX && p.y >= box.minY && p.y <= box.maxY && screenQuad.contains(p)
                    var v = onScreen ? screenLevel : wallLevel
                    if onScreen && glossy {
                        for f in fingers {
                            guard let g = f.reflectionGapPx else { continue }
                            let mirrorY = f.tip.y + g / 2
                            guard p.y > mirrorY else { continue }
                            let q = Point2(p.x, 2 * mirrorY - p.y)
                            if let fi = f.intensity(at: q) {
                                let a = reflectivity * min(1, fi / max(f.brightness, 1) * 1.2)
                                v = v * (1 - a) + fi * a
                            }
                        }
                    }
                    for f in fingers {
                        if let fi = f.intensity(at: p) { v = max(v, fi) }
                        if f.laserSpot {
                            let d = p.distance(to: f.tip + f.axis * (f.widthPx * 0.3))
                            if d <= f.widthPx * 0.4 { v = 252 }
                        }
                    }
                    v += noiseAmplitude * Self.noise(x, y, seed)
                    px[y * width + x] = UInt8(min(255, max(0, v.rounded())))
                }
            }
        }
        return img
    }
}
