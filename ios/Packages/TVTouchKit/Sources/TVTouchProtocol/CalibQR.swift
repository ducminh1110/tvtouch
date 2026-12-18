/// Which screen corner a calibration QR code sits in.
public enum ScreenCorner: String, Sendable, Codable, CaseIterable {
    case topLeft = "TL"
    case topRight = "TR"
    case bottomRight = "BR"
    case bottomLeft = "BL"
}

/// Content of a calibration QR code (protocol.md §4, DECISIONS P13):
/// `TVT1:<TL|TR|BR|BL>:<widthPx>x<heightPx>:<nonce 8 hex>`.
public struct CalibQRPayload: Sendable, Equatable, Hashable {
    public var corner: ScreenCorner
    public var widthPx: Int
    public var heightPx: Int
    public var nonce: String

    public init(corner: ScreenCorner, widthPx: Int, heightPx: Int, nonce: String) {
        self.corner = corner
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.nonce = nonce
    }

    /// Parses a payload; returns `nil` for anything that is not a well-formed TVT1 code.
    public static func parse(_ s: String) -> CalibQRPayload? {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "TVT1",
              let corner = ScreenCorner(rawValue: String(parts[1])) else { return nil }
        let dims = parts[2].split(separator: "x", omittingEmptySubsequences: false)
        guard dims.count == 2, let w = Int(dims[0]), let h = Int(dims[1]), w > 0, h > 0 else { return nil }
        let nonce = String(parts[3])
        guard nonce.count == 8, nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return CalibQRPayload(corner: corner, widthPx: w, heightPx: h, nonce: nonce)
    }

    /// The payload string.
    public var string: String { "TVT1:\(corner.rawValue):\(widthPx)x\(heightPx):\(nonce)" }
}

/// Geometry of the four calibration QR codes on the display (protocol.md §4):
/// margin `m = 0.02·H`, side `s = qrSize·H`; the top-left corner of each code is
/// `TL (m, m)`, `TR (W−m−s, m)`, `BR (W−m−s, H−m−s)`, `BL (m, H−m−s)` in physical pixels.
public struct CalibQRGeometry: Sendable, Equatable {
    public static let marginFraction = 0.02
    public static let defaultQRSize = 0.12

    public var widthPx: Double
    public var heightPx: Double
    public var qrSize: Double

    public init(widthPx: Double, heightPx: Double, qrSize: Double = CalibQRGeometry.defaultQRSize) {
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.qrSize = qrSize
    }

    public var margin: Double { Self.marginFraction * heightPx }
    public var side: Double { qrSize * heightPx }

    /// Top-left corner of the code at `corner`, in display pixels.
    public func origin(of corner: ScreenCorner) -> (x: Double, y: Double) {
        let m = margin, s = side, w = widthPx, h = heightPx
        switch corner {
        case .topLeft: return (m, m)
        case .topRight: return (w - m - s, m)
        case .bottomRight: return (w - m - s, h - m - s)
        case .bottomLeft: return (m, h - m - s)
        }
    }

    /// The four corners of the code in display pixels, ordered as the code's own
    /// top-left, top-right, bottom-right, bottom-left (codes are drawn upright).
    public func corners(of corner: ScreenCorner) -> [(x: Double, y: Double)] {
        let o = origin(of: corner), s = side
        return [(o.x, o.y), (o.x + s, o.y), (o.x + s, o.y + s), (o.x, o.y + s)]
    }

    /// Centre of the code in display pixels.
    public func center(of corner: ScreenCorner) -> (x: Double, y: Double) {
        let o = origin(of: corner)
        return (o.x + side / 2, o.y + side / 2)
    }
}
