import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import TVTouchProtocol
import TVInterface

/// Everything on the TV. Sizes come from the TV height so the interface scales to any TV.
struct TVRootView: View {
    @Environment(TVDisplayModel.self) private var tv

    var body: some View {
        GeometryReader { g in
            let W = g.size.width, H = g.size.height
            ZStack(alignment: .topLeading) {
                Color.black
                if tv.hasPicture {
                    RemoteVideoView(sink: tv.video)
                        .frame(width: tv.contentRect.w * W, height: tv.contentRect.h * H)
                        .offset(x: tv.contentRect.x * W, y: tv.contentRect.y * H)
                } else {
                    VStack(spacing: H * 0.02) {
                        Image(systemName: "hand.tap").font(.system(size: H * 0.12))
                        Text(verbatim: "TVTouch").font(.system(size: H * 0.06, weight: .bold))
                    }
                    .foregroundStyle(.white.opacity(0.25))
                    .frame(width: W, height: H)
                }
                ForEach(tv.elements, id: \.id) { e in
                    TVElementView(element: e, hot: tv.hot == e.id, H: H)
                        .frame(width: e.frame.w * W, height: e.frame.h * H)
                        .offset(x: e.frame.x * W, y: e.frame.y * H)
                }
                if tv.ui.settings.showRings {
                    ForEach(tv.rings) { r in
                        Circle()
                            .stroke(r.touching ? Color.cyan : Color.white.opacity(0.6), lineWidth: H * (r.touching ? 0.006 : 0.003))
                            .background(Circle().fill(r.touching ? Color.cyan.opacity(0.25) : .clear))
                            .frame(width: H * 0.05, height: H * 0.05)
                            .position(x: r.x * W, y: r.y * H)
                    }
                }
                if let p = tv.pattern {
                    CalibrationPatternView(show: p, sizePx: tv.sizePx).frame(width: W, height: H)
                }
                // Setup guide: drawn over the patterns, inside a band they never use (TVLayout.setupBand).
                ForEach(tv.setupElements, id: \.id) { e in
                    TVElementView(element: e, hot: false, H: H)
                        .frame(width: e.frame.w * W, height: e.frame.h * H)
                        .offset(x: e.frame.x * W, y: e.frame.y * H)
                }
            }
            .frame(width: W, height: H)
            .clipped()
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }
}

private struct TVElementView: View {
    let element: TVElement
    let hot: Bool
    let H: CGFloat

    var body: some View {
        let font = Font.system(size: H * 0.028, weight: .medium)
        let radius = H * 0.012
        switch element.kind {
        case .scrim:
            Color.black.opacity(0.45)
        case .panel where element.id.hasPrefix("setup."):
            // Opaque: a material would blur the calibration dots around it into the camera's
            // on/off difference image.
            RoundedRectangle(cornerRadius: H * 0.02).fill(Color(white: 0.1))
                .overlay(RoundedRectangle(cornerRadius: H * 0.02).stroke(.white.opacity(0.25)))
        case .panel:
            RoundedRectangle(cornerRadius: H * 0.02).fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: H * 0.02).stroke(.white.opacity(0.15)))
        case .title(let key):
            Text(LocalizedStringKey(key)).font(.system(size: H * 0.036, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        case let .label(key, verbatim):
            Group { if verbatim { Text(verbatim: key) } else { Text(LocalizedStringKey(key)) } }
                .font(font).foregroundStyle(.white.opacity(0.85))
                .lineLimit(2).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        case let .button(key, icon, style):
            HStack(spacing: H * 0.012) {
                Image(systemName: icon)
                if !key.isEmpty { Text(LocalizedStringKey(key)) }
                Spacer(minLength: 0)
            }
            .font(font).padding(.horizontal, H * 0.02)
            .foregroundStyle(style == .destructive ? Color.red : .white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: radius).fill(fill(style)))
        case let .toggle(key, on):
            HStack {
                Text(LocalizedStringKey(key)).font(font).foregroundStyle(.white)
                Spacer()
                Capsule().fill(on ? Color.green : Color.gray.opacity(0.5))
                    .frame(width: H * 0.07, height: H * 0.038)
                    .overlay(Circle().fill(.white).padding(H * 0.004), alignment: on ? .trailing : .leading)
            }
            .padding(.horizontal, H * 0.02)
            .background(RoundedRectangle(cornerRadius: radius).fill(.white.opacity(hot ? 0.18 : 0.08)))
        case let .segmented(keys, selected, index):
            Text(LocalizedStringKey(keys[index])).font(font)
                .foregroundStyle(selected == index ? .black : .white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: radius).fill(selected == index ? Color.white : .white.opacity(hot ? 0.18 : 0.08)))
                .padding(.horizontal, H * 0.003)
        case let .slider(key, value):
            VStack(alignment: .leading, spacing: H * 0.006) {
                Text(LocalizedStringKey(key)).font(.system(size: H * 0.022)).foregroundStyle(.white.opacity(0.8))
                GeometryReader { s in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(Color.accentColor).frame(width: s.size.width * value)
                        Circle().fill(.white).frame(width: s.size.height * 1.6, height: s.size.height * 1.6)
                            .offset(x: s.size.width * value - s.size.height * 0.8)
                    }
                }
                .frame(height: H * 0.014)
            }
            .padding(.horizontal, H * 0.02)
        case let .field(key, value, secure, focused):
            HStack {
                Text(LocalizedStringKey(key)).font(.system(size: H * 0.022)).foregroundStyle(.white.opacity(0.7))
                    .frame(width: H * 0.22, alignment: .leading)
                Text(verbatim: secure ? String(repeating: "•", count: value.count) : value).font(font).foregroundStyle(.white)
                if focused { Rectangle().fill(.white).frame(width: 2, height: H * 0.03) }
                Spacer()
            }
            .padding(.horizontal, H * 0.02)
            .background(RoundedRectangle(cornerRadius: radius).fill(.white.opacity(focused ? 0.2 : 0.08)))
            .overlay(RoundedRectangle(cornerRadius: radius).stroke(focused ? Color.accentColor : .clear, lineWidth: 2))
        case let .item(title, subtitle, selected):
            HStack(spacing: H * 0.015) {
                Image(systemName: "desktopcomputer").font(font)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title).font(font)
                    Text(verbatim: subtitle).font(.system(size: H * 0.018)).opacity(0.7)
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }
            .foregroundStyle(.white).padding(.horizontal, H * 0.02)
            .background(RoundedRectangle(cornerRadius: radius).fill(.white.opacity(hot ? 0.2 : 0.08)))
        case let .key(label, highlighted):
            Text(verbatim: label).font(.system(size: H * 0.03, weight: .medium)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: radius * 0.7).fill(.white.opacity(hot || highlighted ? 0.35 : 0.14)))
        case .ball:
            Circle().fill(.ultraThinMaterial)
                .overlay(Circle().stroke(.white.opacity(0.8), lineWidth: H * 0.004).padding(H * 0.012))
                .overlay(Circle().fill(.white.opacity(hot ? 0.5 : 0.25)).padding(H * 0.022))
                .shadow(radius: H * 0.01)
        case .progress(let v):
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(Color.cyan).frame(width: g.size.width * v)
                }
            }
        }
    }

    private func fill(_ s: TVElement.Style) -> Color {
        switch s {
        case .primary: Color.accentColor.opacity(hot ? 1 : 0.85)
        case .destructive: Color.red.opacity(hot ? 0.3 : 0.15)
        case .normal: Color.white.opacity(hot ? 0.2 : 0.08)
        }
    }
}

/// Draws a `calib_show` pattern at exact TV pixels (protocol.md §4, `PatternLayout`).
struct CalibrationPatternView: View {
    let show: CalibShow
    let sizePx: CGSize

    var body: some View {
        Canvas { ctx, size in
            let w = Int(sizePx.width), h = Int(sizePx.height)
            let sx = size.width / sizePx.width, sy = size.height / sizePx.height
            for p in PatternLayout.build(show, width: w, height: h) {
                switch p {
                case let .rect(x, y, rw, rh, white):
                    ctx.fill(Path(CGRect(x: x * sx, y: y * sy, width: rw * sx, height: rh * sy)), with: .color(white ? .white : .black))
                case let .circle(cx, cy, d, white):
                    ctx.fill(Path(ellipseIn: CGRect(x: (cx - d / 2) * sx, y: (cy - d / 2) * sy, width: d * sx, height: d * sy)),
                             with: .color(white ? .white : .black))
                case let .qr(x, y, side, payload):
                    guard let img = QRImage.make(payload) else { continue }
                    let module = side / Double(img.width)
                    let quiet = Double(PatternLayout.quietModules) * module
                    ctx.fill(Path(CGRect(x: (x - quiet) * sx, y: (y - quiet) * sy, width: (side + 2 * quiet) * sx, height: (side + 2 * quiet) * sy)),
                             with: .color(.white))
                    var c = ctx
                    c.interpolationQuality = .none   // crisp modules
                    c.draw(Image(decorative: img, scale: 1), in: CGRect(x: x * sx, y: y * sy, width: side * sx, height: side * sy))
                }
            }
        }
        .background(Color.black)
    }
}

/// QR images without quiet zone: CIQRCodeGenerator output, cropped to the dark modules so the
/// code's outer corners land exactly on the protocol's corner points.
enum QRImage {
    private static let context = CIContext()
    nonisolated(unsafe) private static var cache: [String: CGImage] = [:]

    static func make(_ payload: String) -> CGImage? {
        if let c = cache[payload] { return c }
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(payload.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage, let full = context.createCGImage(out, from: out.extent) else { return nil }
        let cropped = cropToDark(full) ?? full
        cache[payload] = cropped
        return cropped
    }

    private static func cropToDark(_ img: CGImage) -> CGImage? {
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] < 128 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Bitmap rows from CGContext are top-down in memory for this context.
        return img.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}

/// Hosts the `AVSampleBufferDisplayLayer`. The decoded buffer may be larger than the visible
/// desktop (coded size); only its top-left `visible` part is shown, so the layer is scaled up
/// and clipped.
struct RemoteVideoView: UIViewRepresentable {
    let sink: RemoteVideoSink

    final class V: UIView {
        var sink: RemoteVideoSink?
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let sink else { return }
            let s = sink.sizes
            let fx = s.visible.width > 0 ? s.buffer.width / s.visible.width : 1
            let fy = s.visible.height > 0 ? s.buffer.height / s.visible.height : 1
            CATransaction.begin(); CATransaction.setDisableActions(true)
            sink.layer.frame = CGRect(x: 0, y: 0, width: bounds.width * fx, height: bounds.height * fy)
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> V {
        let v = V()
        v.clipsToBounds = true
        v.backgroundColor = .black
        v.sink = sink
        v.layer.addSublayer(sink.layer)
        sink.onSizeChange = { [weak v] _, _ in DispatchQueue.main.async { v?.setNeedsLayout() } }
        return v
    }

    func updateUIView(_ v: V, context: Context) { v.setNeedsLayout() }
}
