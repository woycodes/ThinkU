import AppKit
import SwiftUI
import ThinkUKit

struct ServerSettingsView: View {
    @Environment(AppState.self) private var state
    @Binding var draft: ServerSettings?
    @State private var showsLog = false

    var body: some View {
        SettingsPage(title: "Server", about: "Ollama yang menjalankan model di Mac ini.") {
            if let server = state.server {
                status(server)
                if draft != nil { settings(Binding(get: { draft ?? server.settings }, set: { draft = $0 })) }
                log(server.log)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .toggleStyle(RowSwitch())
        .onAppear { state.command(.getServer) }
    }

    static func label(_ status: String) -> String {
        switch status {
        case "running": "Berjalan"
        case "starting": "Memulai…"
        case "external": "Server luar"
        case "failed": "Gagal"
        default: "Berhenti"
        }
    }

    private func status(_ server: ServerInfo) -> some View {
        SettingsGroup(note: server.status == "external"
            ? "Ada Ollama lain yang sudah memakai port ini, jadi ThinkU memakainya. Setelan di bawah (selain port) baru berlaku setelah Ollama itu dimatikan dan server dijalankan ulang." : nil) {
            HStack(spacing: 10) {
                Circle().fill(color(server.status)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.label(server.status)).fontWeight(.medium)
                    Text(server.status == "failed" ? "Penyebabnya ada di log di bawah" : "Ollama \(server.version.isEmpty ? "" : server.version + " ")· port \(String(server.settings.port))")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer()
                if server.status == "running" {
                    Button { state.command(.stopServer) } label: { Text("Hentikan").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                }
                Button { state.command(.restartServer) } label: { Text(server.status == "running" ? "Jalankan ulang" : "Jalankan").small() }
                    .buttonStyle(Ghost(filled: true, radius: 8)).disabled(server.status == "starting")
            }
        }
    }

    private func color(_ status: String) -> Color {
        switch status {
        case "running", "external": Theme.added
        case "failed": Theme.warning
        default: Theme.muted
        }
    }

    @ViewBuilder private func settings(_ draft: Binding<ServerSettings>) -> some View {
        SettingsGroup("Jaringan") {
            SettingsRow("Port") {
                TextField("Port", value: Binding(get: { draft.wrappedValue.port }, set: { draft.wrappedValue.port = min(max($0, 1), 65535) }),
                          format: .number.grouping(.never))
                    .field().multilineTextAlignment(.trailing).frame(width: 90)
            }
            Toggle(isOn: draft.expose) {
                Text("Buka ke jaringan lokal")
                Text("Perangkat lain di jaringan yang sama bisa memakai model tanpa kata sandi.").font(.caption).foregroundStyle(Theme.muted)
            }
            Toggle("Jalankan server saat ThinkU dibuka", isOn: draft.autoStart)
        }
        SettingsGroup("Model") {
            SettingsRow("Folder model", "\(draft.wrappedValue.modelsDir)\nHanya menunjuk folder lain. Untuk memindahkan file, buka Model.") {
                Button { chooseFolder(draft) } label: { Text("Ganti…").small() }.buttonStyle(Ghost(filled: true, radius: 8))
            }
            SettingsRow("Panjang konteks", "Agent paling baik dengan 32k atau lebih, asal RAM cukup.") {
                Picker("Panjang konteks", selection: draft.contextLength) {
                    ForEach([4096, 8192, 16384, 32768, 65536, 131072], id: \.self) { Text("\($0 / 1024)k").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            SettingsRow("Simpan model di RAM", "Setelah dipakai terakhir kali.") {
                Picker("Simpan model di RAM", selection: draft.keepAlive) {
                    Text("Langsung dilepas").tag("0")
                    Text("5 menit").tag("5m")
                    Text("30 menit").tag("30m")
                    Text("1 jam").tag("1h")
                    Text("Selamanya").tag("-1")
                }
                .labelsHidden().fixedSize()
            }
        }
        SettingsGroup("Kinerja") {
            SettingsRow("Permintaan paralel") { stepper("Permintaan paralel", draft.numParallel) }
            SettingsRow("Model termuat maksimum") { stepper("Model termuat maksimum", draft.maxLoaded) }
            Toggle("Flash attention", isOn: draft.flashAttention)
            SettingsRow("Tipe KV cache", "Tipe yang lebih kecil menghemat RAM, sedikit kurang akurat.") {
                Picker("Tipe KV cache", selection: draft.kvCacheType) {
                    Text("f16 (paling akurat)").tag("f16")
                    Text("q8_0 (hemat RAM)").tag("q8_0")
                    Text("q4_0 (paling hemat)").tag("q4_0")
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private func stepper(_ title: String, _ value: Binding<Int>) -> some View {
        HStack(spacing: 8) {
            Text("\(value.wrappedValue)").monospacedDigit()
            Stepper(title, value: value, in: 1...16).labelsHidden()
        }
    }

    private func log(_ text: String) -> some View {
        SettingsGroup {
            Button { showsLog.toggle() } label: {
                HStack {
                    Text("Log server")
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted).rotationEffect(.degrees(showsLog ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsLog {
                VStack(alignment: .trailing, spacing: 8) {
                    ScrollView {
                        Text(text.isEmpty ? "Belum ada log dari server yang dijalankan ThinkU." : text)
                            .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom)
                    .frame(height: 160)
                    Button { state.command(.getServer) } label: { Text("Segarkan").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                }
            }
        }
    }

    private func chooseFolder(_ draft: Binding<ServerSettings>) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let path = panel.url?.path { draft.wrappedValue.modelsDir = path }
    }
}
