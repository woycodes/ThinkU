import AppKit
import SwiftUI
import ThinkUKit

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    /// Server settings being edited; kept here so closing cannot drop them unnoticed.
    @State private var draft: ServerSettings?
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading) {
            Text("Setting").font(.headline).padding(.horizontal, 20).padding(.top, 8)
            TabView {
                Tab("Server", systemImage: "server.rack") { ServerSettingsView(draft: $draft) }
                Tab("Model", systemImage: "cpu") { ModelSettingsView() }
                Tab("Skill", systemImage: "wand.and.stars") { SkillSettingsView() }
                Tab("MCP", systemImage: "puzzlepiece.extension") { MCPSettingsView() }
            }
            HStack {
                if let banner = state.errorBanner { Text(banner.message).foregroundStyle(Theme.warning).lineLimit(2) }
                Spacer()
                Button("Selesai") {
                    if let draft, draft != state.server?.settings { asking = true } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 16)
        }
        .padding(.top, 8)
        .frame(width: 620, height: 600)
        .onChange(of: state.server?.settings, initial: true) { _, saved in draft = saved }
        .confirmationDialog("Setelan server belum diterapkan", isPresented: $asking) {
            Button("Terapkan dan jalankan ulang") {
                if let draft { state.command(.setServer(draft)) }
                dismiss()
            }
            Button("Buang perubahan", role: .destructive) { dismiss() }
        }
    }
}

private struct ServerSettingsView: View {
    @Environment(AppState.self) private var state
    @Binding var draft: ServerSettings?

    var body: some View {
        Form {
            if let server = state.server {
                status(server)
                if draft != nil { settings(Binding(get: { draft ?? server.settings }, set: { draft = $0 }), saved: server.settings) }
                Section("Log") {
                    ScrollView {
                        Text(server.log.isEmpty ? "Belum ada log dari server yang dijalankan ThinkU." : server.log)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom)
                    .frame(height: 120)
                }
            } else {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .onAppear { state.command(.getServer) }
    }

    private func status(_ server: ServerInfo) -> some View {
        Section("Status") {
            LabeledContent("Ollama \(server.version)") {
                Text(label(server.status)).foregroundStyle(server.status == "failed" ? Theme.warning : Theme.muted)
            }
            if server.status == "external" {
                Text("Ada Ollama lain yang sudah memakai port ini. ThinkU memakainya, jadi setelan di bawah (selain port) baru berlaku setelah Ollama itu dimatikan dan server dijalankan ulang.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button(server.status == "running" ? "Jalankan ulang" : "Jalankan") { state.command(.restartServer) }
                    .disabled(server.status == "starting")
                Button("Hentikan") { state.command(.stopServer) }.disabled(server.status != "running")
                Spacer()
                Button("Segarkan") { state.command(.getServer) }
            }
        }
    }

    private func label(_ status: String) -> String {
        switch status {
        case "running": "Berjalan"
        case "starting": "Memulai…"
        case "external": "Memakai server di luar ThinkU"
        case "failed": "Gagal dijalankan, lihat log"
        default: "Berhenti"
        }
    }

    @ViewBuilder private func settings(_ draft: Binding<ServerSettings>, saved: ServerSettings) -> some View {
        Section("Jaringan") {
            TextField("Port", value: Binding(get: { draft.wrappedValue.port },
                                              set: { draft.wrappedValue.port = min(max($0, 1), 65535) }),
                      format: .number.grouping(.never))
            Toggle(isOn: draft.expose) {
                Text("Buka ke jaringan lokal")
                Text("Perangkat lain di jaringan yang sama bisa memakai model tanpa kata sandi.")
            }
            Toggle("Jalankan server saat ThinkU dibuka", isOn: draft.autoStart)
        }
        Section("Model") {
            LabeledContent("Folder model") {
                Text(draft.wrappedValue.modelsDir).lineLimit(1).truncationMode(.middle)
                Button("Ganti…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let path = panel.url?.path { draft.wrappedValue.modelsDir = path }
                }
            }
            Picker("Panjang konteks bawaan", selection: draft.contextLength) {
                ForEach([4096, 8192, 16384, 32768, 65536, 131072], id: \.self) { Text("\($0 / 1024)k").tag($0) }
            }
            Picker("Simpan model di RAM", selection: draft.keepAlive) {
                Text("Langsung dilepas").tag("0")
                Text("5 menit").tag("5m")
                Text("30 menit").tag("30m")
                Text("1 jam").tag("1h")
                Text("Selamanya").tag("-1")
            }
        }
        Section("Kinerja") {
            Stepper("Permintaan paralel: \(draft.wrappedValue.numParallel)", value: draft.numParallel, in: 1...16)
            Stepper("Model termuat maksimum: \(draft.wrappedValue.maxLoaded)", value: draft.maxLoaded, in: 1...16)
            Toggle("Flash attention", isOn: draft.flashAttention)
            Picker("Tipe KV cache", selection: draft.kvCacheType) {
                Text("f16 (paling akurat)").tag("f16")
                Text("q8_0 (hemat RAM)").tag("q8_0")
                Text("q4_0 (paling hemat)").tag("q4_0")
            }
        }
        Section {
            HStack {
                Spacer()
                Button("Batalkan") { self.draft = saved }.disabled(draft.wrappedValue == saved)
                Button("Terapkan dan jalankan ulang") { state.command(.setServer(draft.wrappedValue)) }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.wrappedValue == saved)
            }
        }
    }
}

private struct ModelSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var deleting: ModelInfo?
    @State private var adding = false

    var body: some View {
        Form {
            Section("Model terpasang") {
                if state.models.isEmpty { Text("Belum ada model.").foregroundStyle(.secondary) }
                ForEach(state.models) { model in
                    HStack {
                        Text(model.name)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file)).foregroundStyle(.secondary)
                        Button { deleting = model } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).help("Hapus model")
                    }
                }
                Button("Tambah model…") { adding = true }
                Text("Panjang konteks diatur di bagian Server. Agent paling baik dengan 32k atau lebih, asal RAM cukup.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $adding) { AddModelView() }
        .confirmationDialog("Hapus model ini?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { model in
            Button("Hapus permanen", role: .destructive) { state.command(.deleteModel(name: model.name)) }
        } message: { model in
            Text("“\(model.name)” akan dihapus dari disk dan harus diunduh lagi.")
        }
    }
}

private struct SkillSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var deleting: SkillInfo?

    var body: some View {
        Form {
            Section("Skill") {
                if state.skills.isEmpty {
                    Text("Seret file .md atau folder berisi SKILL.md ke sini.").foregroundStyle(.secondary)
                }
                ForEach(state.skills) { skill in
                    HStack {
                        Toggle(isOn: Binding(get: { skill.enabled }, set: { state.command(.setSkillEnabled(name: skill.name, enabled: $0)) })) {
                            Text(skill.name)
                            Text(skill.description).lineLimit(2)
                        }
                        Button { deleting = skill } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
                Button("Pasang skill…", action: choose)
            }
        }
        .formStyle(.grouped)
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach { state.command(.installSkill(path: $0.path)) }
            return !urls.isEmpty
        }
        .confirmationDialog("Hapus skill ini?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { skill in
            Button("Hapus permanen", role: .destructive) { state.command(.deleteSkill(name: skill.name)) }
        } message: { skill in
            Text("Skill “\(skill.name)” akan dihapus dari ThinkU.")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Pasang"
        if panel.runModal() == .OK {
            panel.urls.forEach { state.command(.installSkill(path: $0.path)) }
        }
    }
}
