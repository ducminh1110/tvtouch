import SwiftUI

/// Placement guide (spec §3 screen 1).
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 32) {
            PlacementIllustration().frame(maxWidth: 320, maxHeight: 220)
            VStack(alignment: .leading, spacing: 12) {
                Text("welcome.title").font(.largeTitle.bold())
                Label("welcome.step.place", systemImage: "iphone.gen3.landscape")
                Label("welcome.step.angle", systemImage: "angle")
                Label("welcome.step.stable", systemImage: "lock")
                Label("welcome.step.light", systemImage: "hand.tap")
                Button { model.screen = .hostPicker } label: { Text("welcome.continue").frame(minWidth: 200) }
                    .buttonStyle(.borderedProminent).padding(.top, 8)
                Button { model.screen = .directConnect } label: { Label("welcome.direct", systemImage: "display").frame(minWidth: 200) }
                    .buttonStyle(.bordered)
                HStack(spacing: 8) {
                    AirPlayButton().frame(width: 36, height: 36)
                    Text(model.tvActive ? "welcome.airplay.active" : "welcome.airplay").font(.caption)
                }
                Text(verbatim: TVDisplayModel.shared.diagnostics).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding()
    }
}

/// TV seen from the side with the iPhone below it, tilted up ~30°.
struct PlacementIllustration: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                RoundedRectangle(cornerRadius: 6).stroke(.secondary, lineWidth: 3)
                    .frame(width: w * 0.7, height: h * 0.55).position(x: w * 0.5, y: h * 0.32)
                Image(systemName: "iphone.gen3.landscape").font(.system(size: h * 0.18))
                    .rotationEffect(.degrees(-30)).position(x: w * 0.5, y: h * 0.85)
                Path { p in
                    p.move(to: CGPoint(x: w * 0.5, y: h * 0.8))
                    p.addLine(to: CGPoint(x: w * 0.15, y: h * 0.05))
                    p.move(to: CGPoint(x: w * 0.5, y: h * 0.8))
                    p.addLine(to: CGPoint(x: w * 0.85, y: h * 0.05))
                }.stroke(.tint, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                Text("welcome.angleHint").font(.caption).position(x: w * 0.85, y: h * 0.75)
            }
        }
    }
}
