import SwiftUI
import DirectControl

/// Direct control: enter IP / user / password and control the computer over RDP,
/// without installing TVTouch Host.
struct DirectConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var host = ""
    @State private var port = "3389"
    @State private var user = ""
    @State private var password = ""
    @State private var name = ""
    @State private var resolution = 0
    @State private var inch = "55"
    @State private var error: String?

    private let resolutions: [(Int, Int)] = [(1920, 1080), (1280, 720), (2560, 1440), (3840, 2160)]

    var body: some View {
        Form {
            Section {
                Text("direct.intro").font(.callout)
                Label("direct.warning.console", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !model.directTargets.isEmpty {
                Section("direct.saved") {
                    ForEach(model.directTargets) { t in
                        Button { Task { await model.connectDirect(saved: t) } } label: {
                            VStack(alignment: .leading) {
                                Text(t.displayName)
                                Text("\(t.username) @ \(t.host):\(t.port)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in idx.map { model.directTargets[$0] }.forEach(model.removeDirect) }
                }
            }
            Section("direct.new") {
                TextField("direct.name", text: $name)
                TextField("direct.host", text: $host).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("direct.port", text: $port).keyboardType(.numberPad)
                TextField("direct.user", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("direct.password", text: $password)
                Picker("direct.resolution", selection: $resolution) {
                    ForEach(resolutions.indices, id: \.self) { i in Text(verbatim: "\(resolutions[i].0)×\(resolutions[i].1)").tag(i) }
                }
                TextField("direct.inch", text: $inch).keyboardType(.decimalPad)
            }
            if let error { Text(LocalizedStringKey(error)).foregroundStyle(.red) }
            Section {
                Button { connect() } label: {
                    if model.directStatus == .connecting { ProgressView() } else { Label("direct.connect", systemImage: "display") }
                }
                .disabled(model.directStatus == .connecting)
                Button("direct.back") { model.screen = .welcome }
            }
        }
        .navigationTitle(Text("direct.title"))
    }

    private func connect() {
        let p = Int(port) ?? 0
        if let e = DirectTarget.validate(host: host, port: p, username: user) { error = e; return }
        if password.isEmpty { error = "direct.error.password"; return }
        error = nil
        let r = resolutions[resolution]
        let t = DirectTarget(name: name, host: host.trimmingCharacters(in: .whitespaces), port: p,
                             username: user.trimmingCharacters(in: .whitespaces),
                             desktopWidth: r.0, desktopHeight: r.1,
                             diagonalInch: Double(inch.replacingOccurrences(of: ",", with: ".")))
        Task { await model.connectDirect(new: t, password: password) }
    }
}

/// Mark the four TV corners on the camera preview (no Host overlay exists in direct mode).
struct DirectCornersView: View {
    @Environment(AppModel.self) private var model
    @State private var corners: [CGPoint] = [CGPoint(x: 0.15, y: 0.15), CGPoint(x: 0.85, y: 0.15),
                                            CGPoint(x: 0.85, y: 0.85), CGPoint(x: 0.15, y: 0.85)]

    var body: some View {
        HStack(spacing: 16) {
            GeometryReader { g in
                ZStack {
                    CameraPreview(session: model.camera.session)
                    Path { p in
                        p.addLines(corners.map { CGPoint(x: $0.x * g.size.width, y: $0.y * g.size.height) })
                        p.closeSubpath()
                    }.stroke(.green, lineWidth: 2)
                    ForEach(0..<4, id: \.self) { i in
                        Circle().fill(.green.opacity(0.8)).frame(width: 34, height: 34)
                            .overlay(Text(verbatim: ["TL", "TR", "BR", "BL"][i]).font(.caption2.bold()).foregroundStyle(.black))
                            .position(x: corners[i].x * g.size.width, y: corners[i].y * g.size.height)
                            .gesture(DragGesture().onChanged { v in
                                corners[i] = CGPoint(x: min(max(0, v.location.x / g.size.width), 1),
                                                     y: min(max(0, v.location.y / g.size.height), 1))
                            })
                    }
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 12) {
                Text(model.connectedHostName ?? "").font(.headline)
                Text("direct.corners.help").font(.caption)
                Button { Task { if let q = await model.suggestScreenCorners() { corners = q } } } label: {
                    Label("direct.corners.detect", systemImage: "rectangle.dashed")
                }.buttonStyle(.bordered)
                Button { Task { await model.runAutoFrame() } } label: { Label("align.autoframe", systemImage: "viewfinder") }
                    .buttonStyle(.bordered).disabled(model.isFraming)
                Button { model.finishDirectCorners(corners) } label: { Label("direct.corners.done", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent)
                Button("direct.disconnect", role: .destructive) { model.disconnectDirect() }
            }
            .frame(width: 260)
        }
        .padding()
    }
}
