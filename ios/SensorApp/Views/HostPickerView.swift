import SwiftUI
import Transport

/// Host selection: Bonjour list, paired hosts, pairing QR, 6-digit code, manual IP (spec §3 screen 2).
struct HostPickerView: View {
    @Environment(AppModel.self) private var model
    @State private var manualIP = ""
    @State private var code = ""
    @State private var codeHost: DiscoveredHost?
    @State private var scanning = false

    var body: some View {
        List {
            Section("host.status") { Text(model.connectionStatus).foregroundStyle(.secondary) }
            if !model.pairedHosts.isEmpty {
                Section("host.paired") {
                    ForEach(model.pairedHosts) { h in
                        Button(h.hostName) { Task { await model.connect(paired: h) } }
                    }
                }
            }
            Section("host.discovered") {
                if model.discovered.isEmpty { Text("host.searching").foregroundStyle(.secondary) }
                ForEach(model.discovered) { h in
                    HStack {
                        Button(h.displayName) { Task { await model.connect(host: h) } }
                        Spacer()
                        Button("host.code.use") { codeHost = h }.buttonStyle(.bordered)
                    }
                }
            }
            Section {
                Button { scanning = true } label: { Label("host.qr.scan", systemImage: "qrcode.viewfinder") }
            } footer: { Text("host.qr.footer") }
            Section("host.manual") {
                TextField("host.manual.placeholder", text: $manualIP).keyboardType(.numbersAndPunctuation)
                Button("host.connect") { Task { await model.connect(manualIP: manualIP) } }.disabled(manualIP.isEmpty)
            }
        }
        .navigationTitle(Text("host.title"))
        .onAppear { model.startBrowsing() }
        .onDisappear { model.stopBrowsing() }
        .fullScreenCover(isPresented: $scanning) {
            QRScannerView { value in
                scanning = false
                Task { await model.connect(pairingURI: value) }
            } onCancel: { scanning = false }
        }
        .sheet(item: $codeHost) { host in
            NavigationStack {
                Form {
                    Section {
                        TextField("host.code.placeholder", text: $code).keyboardType(.numberPad).font(.title.monospacedDigit())
                    } footer: { Text("host.code.weaker") }
                    Button("host.connect") {
                        codeHost = nil
                        Task { await model.connect(code: code, host: host) }
                    }.disabled(code.count != 6)
                }
                .navigationTitle(Text(host.displayName))
            }
        }
    }
}
