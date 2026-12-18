import SwiftUI
import AVFoundation
import CalibrationKit

/// Camera preview with the detected screen quad and traffic lights (spec §3 screen 3, AUTOFRAME.md).
struct AlignmentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                CameraPreview(session: model.camera.session)
                QuadOverlay(quad: model.detectedQuad)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 10) {
                Text(model.connectedHostName ?? "").font(.headline)
                TrafficRow(title: "align.coverage", light: model.framing?.coverageLight ?? .red)
                TrafficRow(title: "align.sharpness", light: model.sharpnessLight)
                TrafficRow(title: "align.light", light: model.lightLight)
                TrafficRow(title: "align.angle", light: model.framing == nil ? .red : (model.framing?.centeringHint == nil ? .green : .yellow))
                if let hint = model.framing?.centeringHint { Text(LocalizedStringKey("align.hint.\(hint.rawValue)")).font(.caption) }
                Text("align.lens \(model.lensName) \(model.zoomFactor, specifier: "%.2f")").font(.caption.monospaced())
                Button { Task { await model.runAutoFrame() } } label: {
                    if model.isFraming { ProgressView() } else { Label("align.autoframe", systemImage: "viewfinder") }
                }.buttonStyle(.bordered).disabled(model.isFraming)
                Button { Task { await model.startCalibration() } } label: { Label("align.calibrate", systemImage: "scope") }
                    .buttonStyle(.borderedProminent)
                Button("align.start") { model.startRunning() }.disabled(model.detectedQuad == nil)
            }
            .frame(width: 260)
        }
        .padding()
    }
}

struct TrafficRow: View {
    let title: LocalizedStringKey
    let light: TrafficLight
    var body: some View {
        HStack {
            Circle().fill(light == .green ? .green : (light == .yellow ? .yellow : .red)).frame(width: 14, height: 14)
            Text(title)
        }
    }
}

/// Screen outline over the aspect-fit preview (quad normalized, top-left origin).
struct QuadOverlay: View {
    let quad: Quad?
    var body: some View {
        GeometryReader { g in
            if let q = quad {
                Path { p in
                    let pts = q.corners.map { CGPoint(x: $0.x * g.size.width, y: $0.y * g.size.height) }
                    p.addLines(pts)
                    p.closeSubpath()
                }.stroke(.green, lineWidth: 2)
            }
        }
    }
}

/// `AVCaptureVideoPreviewLayer` host (landscape, aspect fit to match the overlay).
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        if let c = v.previewLayer.connection, c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
