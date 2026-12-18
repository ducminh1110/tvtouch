import Foundation

/// Read access to an 8-bit luma (Y) plane. Implemented by `GrayImage` (tests, replay, stored
/// thumbnails) and by the zero-copy `CVPixelBuffer` adapter in CaptureKit.
///
/// Rows are `bytesPerRow` apart; pixel `(x, y)` is at `y * bytesPerRow + x`.
public protocol LumaPlane {
    var width: Int { get }
    var height: Int { get }
    var bytesPerRow: Int { get }
    /// Calls `body` with the plane's bytes (valid only during the call).
    func withLumaBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R
}

/// An owned 8-bit grayscale image.
public struct GrayImage: LumaPlane, Sendable, Hashable, Codable {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, bytesPerRow: Int? = nil, pixels: [UInt8]) {
        let bpr = bytesPerRow ?? width
        precondition(width > 0 && height > 0 && bpr >= width && pixels.count >= bpr * height, "bad image geometry")
        self.width = width
        self.height = height
        self.bytesPerRow = bpr
        self.pixels = pixels
    }

    /// A uniformly filled image.
    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: fill, count: width * height))
    }

    public func withLumaBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R {
        try pixels.withUnsafeBufferPointer(body)
    }

    @inline(__always) public subscript(x: Int, y: Int) -> UInt8 {
        get { pixels[y * bytesPerRow + x] }
        set { pixels[y * bytesPerRow + x] = newValue }
    }

    /// Copies any luma plane into a tightly packed `GrayImage`.
    public init<L: LumaPlane>(copying plane: L) {
        let w = plane.width, h = plane.height, bpr = plane.bytesPerRow
        var out = [UInt8](repeating: 0, count: w * h)
        plane.withLumaBytes { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let s = UnsafeBufferPointer(rebasing: src[(y * bpr)..<(y * bpr + w)])
                    _ = UnsafeMutableBufferPointer(rebasing: dst[(y * w)..<(y * w + w)]).initialize(from: s)
                }
            }
        }
        self.init(width: w, height: h, pixels: out)
    }

    /// Box-filter downscale by an integer factor.
    public func downscaled(by factor: Int) -> GrayImage {
        GrayImage.downscale(self, factor: factor)
    }

    /// Box-filter downscale of any plane by an integer factor (≥ 1).
    public static func downscale<L: LumaPlane>(_ plane: L, factor: Int) -> GrayImage {
        let f = max(1, factor)
        let w = max(1, plane.width / f), h = max(1, plane.height / f), bpr = plane.bytesPerRow
        var out = [UInt8](repeating: 0, count: w * h)
        let area = f * f
        plane.withLumaBytes { src in
            for y in 0..<h {
                for x in 0..<w {
                    var s = 0
                    for yy in (y * f)..<(y * f + f) {
                        let row = yy * bpr
                        for xx in (x * f)..<(x * f + f) { s += Int(src[row + xx]) }
                    }
                    out[y * w + x] = UInt8(s / area)
                }
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// Bilinear sample at a sub-pixel position (clamped to the image).
    @inline(__always)
    public func sample(_ x: Double, _ y: Double) -> Double {
        let cx = min(max(x, 0), Double(width - 1)), cy = min(max(y, 0), Double(height - 1))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let fx = cx - Double(x0), fy = cy - Double(y0)
        let a = Double(self[x0, y0]), b = Double(self[x1, y0]), c = Double(self[x0, y1]), d = Double(self[x1, y1])
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    /// Mean luma.
    public var mean: Double {
        var s = 0
        for y in 0..<height { for x in 0..<width { s += Int(self[x, y]) } }
        return Double(s) / Double(width * height)
    }

    /// Binary PGM (P5) encoding, used by the session recorder / replay format.
    public func pgmData() -> Data {
        var d = Data("P5\n\(width) \(height)\n255\n".utf8)
        if bytesPerRow == width {
            d.append(contentsOf: pixels[0..<(width * height)])
        } else {
            for y in 0..<height { d.append(contentsOf: pixels[(y * bytesPerRow)..<(y * bytesPerRow + width)]) }
        }
        return d
    }

    public enum PGMError: Error { case malformed }

    /// Parses a binary 8-bit PGM (P5).
    public init(pgm data: Data) throws {
        let bytes = [UInt8](data)
        var i = 0
        func token() throws -> String {
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "#") {
                    while i < bytes.count && bytes[i] != 10 { i += 1 }
                } else if bytes[i] == 32 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 9 {
                    i += 1
                } else { break }
            }
            let start = i
            while i < bytes.count && !(bytes[i] == 32 || bytes[i] == 10 || bytes[i] == 13 || bytes[i] == 9) { i += 1 }
            guard i > start else { throw PGMError.malformed }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }
        guard try token() == "P5", let w = Int(try token()), let h = Int(try token()), let mx = Int(try token()),
              w > 0, h > 0, mx == 255 else { throw PGMError.malformed }
        i += 1 // single whitespace after maxval
        guard bytes.count >= i + w * h else { throw PGMError.malformed }
        self.init(width: w, height: h, pixels: Array(bytes[i..<(i + w * h)]))
    }
}

/// Variance of the Laplacian over a quad ROI on the luma plane — the focus measure of
/// docs/AUTOFRAME.md ("phương sai Laplacian trên kênh Y trong vùng Q").
public enum SharpnessMetric {
    /// - Parameters:
    ///   - roi: region in pixel coordinates; `nil` = whole image (minus a 1 px border).
    ///   - step: sample every `step`-th pixel in x and y (speed/accuracy trade-off).
    public static func varianceOfLaplacian<L: LumaPlane>(_ plane: L, roi: Quad? = nil, step: Int = 2) -> Double {
        let w = plane.width, h = plane.height, bpr = plane.bytesPerRow
        guard w >= 3, h >= 3 else { return 0 }
        var x0 = 1, y0 = 1, x1 = w - 2, y1 = h - 2
        if let roi {
            let bb = roi.boundingBox
            x0 = max(1, Int(bb.minX.rounded(.down))); y0 = max(1, Int(bb.minY.rounded(.down)))
            x1 = min(w - 2, Int(bb.maxX.rounded(.up))); y1 = min(h - 2, Int(bb.maxY.rounded(.up)))
        }
        guard x1 >= x0, y1 >= y0 else { return 0 }
        let s = max(1, step)
        var sum = 0.0, sum2 = 0.0, n = 0.0
        plane.withLumaBytes { p in
            var y = y0
            while y <= y1 {
                var x = x0
                let row = y * bpr
                while x <= x1 {
                    if roi == nil || roi!.contains(Point2(Double(x), Double(y))) {
                        let c = Int(p[row + x])
                        let lap = Int(p[row + x - 1]) + Int(p[row + x + 1]) + Int(p[row - bpr + x]) + Int(p[row + bpr + x]) - 4 * c
                        let l = Double(lap)
                        sum += l
                        sum2 += l * l
                        n += 1
                    }
                    x += s
                }
                y += s
            }
        }
        guard n > 1 else { return 0 }
        let mean = sum / n
        return max(0, sum2 / n - mean * mean)
    }
}
