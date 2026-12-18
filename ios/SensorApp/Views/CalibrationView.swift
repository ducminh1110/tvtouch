import SwiftUI
import CalibrationKit

/// Calibration progress, reprojection RMS and failure hints (spec §3 screen 4).
struct CalibrationView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            Text("calib.title").font(.title.bold())
            if let p = model.calibProgress {
                ProgressView(value: p.fraction)
                Text(stepKey(p.step))
                if let rms = p.rmsPx { Text("calib.rms \(rms, specifier: "%.2f")") }
                if let d = p.dotsFound { Text("calib.dots \(d)") }
            } else {
                ProgressView()
            }
            if let r = model.calibReport {
                Text("calib.rms \(r.rmsPx, specifier: "%.2f")").font(.headline)
            }
            if let hint = model.calibFailureHint {
                Label(hint, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
                Button("calib.retry") { Task { await model.startCalibration() } }.buttonStyle(.borderedProminent)
            }
            Text("calib.crossHint").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("calib.back") { model.screen = .alignment }
                if model.calibProgress?.step == .done { Button("calib.run") { model.startRunning() }.buttonStyle(.borderedProminent) }
            }
        }
        .padding(40)
    }

    private func stepKey(_ s: CalibrationStep) -> LocalizedStringKey {
        switch s {
        case .starting: return "calib.step.starting"
        case .framing: return "calib.step.framing"
        case .focusing: return "calib.step.focusing"
        case .exposure: return "calib.step.exposure"
        case .qr: return "calib.step.qr"
        case .dots(let r, let n): return "calib.step.dots \(r) \(n)"
        case .fitting: return "calib.step.fitting"
        case .crosses(let i, let n): return "calib.step.crosses \(i) \(n)"
        case .saving: return "calib.step.saving"
        case .done: return "calib.step.done"
        case .failed: return "calib.step.failed"
        }
    }
}
