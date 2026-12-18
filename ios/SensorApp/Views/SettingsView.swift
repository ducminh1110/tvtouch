import SwiftUI
import TVTouchProtocol

/// Settings (spec §3 screen 6 + AUTOFRAME toggles).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDebugExport = false

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            Form {
                Section("settings.touch") {
                    VStack(alignment: .leading) {
                        Text("settings.sensitivity \(model.config.sensitivity, specifier: "%.2f")")
                        Slider(value: $model.config.sensitivity, in: 0...1)
                    }
                    Picker("settings.inputMode", selection: $model.config.detectMode) {
                        Text("settings.mode.auto").tag(DetectMode.auto)
                        Text("settings.mode.touch").tag(DetectMode.touch)
                        Text("settings.mode.dwell").tag(DetectMode.dwell)
                    }
                    Toggle("settings.laser", isOn: $model.config.laserEnabled)
                    if model.config.laserEnabled { Text("settings.laser.safety").font(.footnote).foregroundStyle(.orange) }
                    Text("settings.touchLightly").font(.footnote).foregroundStyle(.secondary)
                }
                Section("settings.camera") {
                    Toggle("settings.fastMode", isOn: $model.config.fastMode)
                    if model.lidarAvailable { Toggle("settings.lidar", isOn: $model.config.lidarEnabled) }
                    Toggle("settings.autoframe", isOn: $model.config.autoframeEnabled)
                    Toggle("settings.autoRecalibrate", isOn: $model.config.autoRecalibrateEnabled)
                }
                Section("settings.debug") {
                    Toggle("settings.debugOverlay", isOn: $model.debugOverlay)
                    ShareLink(items: model.logger.files) { Label("settings.exportLogs", systemImage: "square.and.arrow.up") }
                    Toggle("settings.debugExport", isOn: Binding(get: { model.debugExportEnabled },
                                                                 set: { if $0 { confirmDebugExport = true } else { model.debugExportEnabled = false } }))
                }
            }
            .navigationTitle(Text("settings.title"))
            .toolbar { Button("common.done") { model.sendConfigToHost(); dismiss() } }
            .alert(Text("settings.debugExport.warningTitle"), isPresented: $confirmDebugExport) {
                Button("settings.debugExport.enable", role: .destructive) { model.debugExportEnabled = true }
                Button("common.cancel", role: .cancel) {}
            } message: { Text("settings.debugExport.warning") }
        }
    }
}
