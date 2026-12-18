import SwiftUI

@main
struct TVTouchSensorApp: App {
    @UIApplicationDelegateAdaptor(TVAppDelegate.self) private var appDelegate
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in model.scenePhaseChanged(phase) }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Group {
                switch model.screen {
                case .welcome: WelcomeView()
                case .hostPicker: HostPickerView()
                case .alignment: AlignmentView()
                case .calibration: CalibrationView()
                case .running: RunningView()
                case .directConnect: DirectConnectView()
                case .directCorners: DirectCornersView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel(Text("settings.title"))
                }
            }
        }
        .background(TVAccessoryRegistrar().frame(width: 0, height: 0))   // iOS 27 AirPlay scene
        .sheet(isPresented: $model.showSettings) { SettingsView() }
        .alert(Text(model.alert?.title ?? ""), isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("common.ok") { model.alert = nil }
        } message: {
            Text(model.alert?.message ?? "")
        }
        .alert(Text("direct.cert.title"), isPresented: Binding(get: { model.certificatePrompt != nil }, set: { _ in })) {
            Button("direct.cert.accept") { model.certificatePrompt?.answer(true); model.certificatePrompt = nil }
            Button("direct.cert.reject", role: .cancel) { model.certificatePrompt?.answer(false); model.certificatePrompt = nil }
        } message: {
            if let c = model.certificatePrompt {
                Text("direct.cert.message \(c.host) \(c.sha256) \(c.trustedBySystem ? "✓" : "⚠︎")")
            }
        }
    }
}
