import Foundation
import TVTouchProtocol

/// Geometry of the `calib_show` patterns (protocol.md §4), ported from the Host's
/// `CalibrationPattern`/`CalibrationQr` so the iPhone can draw them itself on an AirPlay TV.
/// Pixel units, top-left origin; the background is always opaque black.
public enum PatternLayout {
    public enum Primitive: Sendable, Equatable {
        case rect(x: Double, y: Double, w: Double, h: Double, white: Bool)
        case circle(cx: Double, cy: Double, d: Double, white: Bool)
        /// QR code whose modules (without quiet zone) fill the square; a white quiet zone of
        /// `quietModules` modules is drawn around it by the renderer.
        case qr(x: Double, y: Double, side: Double, payload: String)
    }

    public static let marginFraction = 0.02
    public static let defaultQrSize = 0.12
    public static let quietModules = 4

    /// QR placements: outer corners at (m, m), (W−m−s, m), (W−m−s, H−m−s), (m, H−m−s).
    public static func qrLayout(width w: Int, height h: Int, nonce: String, qrSize: Double?) -> [(corner: String, x: Double, y: Double, side: Double, payload: String)] {
        let s = (qrSize.map { $0 > 0 && $0 < 0.5 ? $0 : defaultQrSize } ?? defaultQrSize) * Double(h)
        let m = marginFraction * Double(h)
        let W = Double(w), H = Double(h)
        let pos: [(String, Double, Double)] = [("TL", m, m), ("TR", W - m - s, m), ("BR", W - m - s, H - m - s), ("BL", m, H - m - s)]
        return pos.map { ($0.0, $0.1, $0.2, s, "TVT1:\($0.0):\(w)x\(h):\(nonce)") }
    }

    public static func build(_ m: CalibShow, width w: Int, height h: Int) -> [Primitive] {
        var list: [Primitive] = [.rect(x: 0, y: 0, w: Double(w), h: Double(h), white: false)]
        let dotD = (m.dotDiameter.flatMap { $0 > 0 && $0 < 0.5 ? $0 : nil } ?? 0.02) * Double(w)
        let pts = m.points ?? []
        switch m.pattern {
        case .black: break
        case .qr:
            list += qrLayout(width: w, height: h, nonce: m.nonce, qrSize: m.qrSize).map { .qr(x: $0.x, y: $0.y, side: $0.side, payload: $0.payload) }
        case .frame:
            list += checker(width: w, height: h)
            list += qrLayout(width: w, height: h, nonce: m.nonce, qrSize: m.qrSize).map { .qr(x: $0.x, y: $0.y, side: $0.side, payload: $0.payload) }
        case .dots:
            if m.on ?? true { list += pts.map { .circle(cx: $0.x * Double(w), cy: $0.y * Double(h), d: dotD, white: true) } }
        case .crosses:
            let size = max(dotD * 2, 24), t = max(2, (Double(h) / 540).rounded())
            for p in pts {
                let cx = p.x * Double(w), cy = p.y * Double(h)
                list.append(.rect(x: cx - size / 2, y: cy - t / 2, w: size, h: t, white: true))
                list.append(.rect(x: cx - t / 2, y: cy - size / 2, w: t, h: size, white: true))
            }
        case .target:
            if let p = pts.first {
                let d = max(dotD * 2.5, 40), cx = p.x * Double(w), cy = p.y * Double(h)
                for (f, white) in [(1.0, true), (0.75, false), (0.5, true), (0.25, false)] { list.append(.circle(cx: cx, cy: cy, d: d * f, white: white)) }
                list.append(.circle(cx: cx, cy: cy, d: max(3, d * 0.08), white: true))
            }
        }
        return list
    }

    /// Checkerboard border `0.02 × H` thick (squares of that side), as the Host draws it.
    public static func checker(width w: Int, height h: Int) -> [Primitive] {
        let t = marginFraction * Double(h)
        guard t >= 1 else { return [] }
        let nx = max(1, Int((Double(w) / t).rounded())), ny = max(1, Int((Double(h) / t).rounded()))
        let cw = Double(w) / Double(nx), ch = Double(h) / Double(ny)
        var out: [Primitive] = []
        for i in 0..<nx {
            out.append(.rect(x: Double(i) * cw, y: 0, w: cw, h: t, white: i % 2 == 0))
            out.append(.rect(x: Double(i) * cw, y: Double(h) - t, w: cw, h: t, white: (nx + i) % 2 == 0))
        }
        if ny > 2 {
            for j in 1..<(ny - 1) {
                out.append(.rect(x: 0, y: Double(j) * ch, w: t, h: ch, white: j % 2 == 0))
                out.append(.rect(x: Double(w) - t, y: Double(j) * ch, w: t, h: ch, white: j % 2 == 0))
            }
        }
        return out
    }
}
