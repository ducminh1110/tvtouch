import SwiftUI

/// Minimal dark running screen with a big pause button (spec §3 screen 5).
struct RunningView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                HStack(spacing: 24) {
                    Text("run.fps \(model.fps, specifier: "%.0f")")
                    Text("run.proc \(model.processingMs, specifier: "%.1f")")
                    if let l = model.latencyMs { Text("run.latency \(l, specifier: "%.0f")") }
                    Text(LocalizedStringKey("thermal.\(model.thermal.rawValue)"))
                }
                .font(.caption.monospaced()).foregroundStyle(.gray)
                if model.batteryWarning { Label("run.battery", systemImage: "battery.25").foregroundStyle(.orange) }
                if model.reflectionFallback { Text("run.dwellFallback").font(.caption).foregroundStyle(.yellow) }
                Button { model.togglePause() } label: {
                    Image(systemName: model.isPaused ? "play.circle.fill" : "pause.circle.fill").font(.system(size: 120))
                }
                .accessibilityLabel(Text(model.isPaused ? "run.resume" : "run.pause"))
                Text("run.touchLightly").font(.footnote).foregroundStyle(.gray)
                Button("run.stop") { model.stopRunning() }.foregroundStyle(.gray)
                if model.debugOverlay {
                    Text(model.debugTracks.map { "\($0.wireId.map(String.init) ?? "-"):\($0.touching ? "T" : "h")" }.joined(separator: " "))
                        .font(.caption2.monospaced()).foregroundStyle(.green)
                }
            }
        }
        .statusBarHidden()
    }
}
