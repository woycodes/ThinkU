import AppKit
import SwiftUI
import ThinkUKit

struct ModelSettingsView: View {
    @Environment(AppState.self) private var state
    @State private var deleting: ModelInfo?
    @State private var name = ""
    @State private var target: String?

    var body: some View {
        @Bindable var state = state
        SettingsPage(title: "Model", about: "Kelola model di Mac ini, atau cari yang baru langsung dari Hugging Face.") {
            Segments(value: $state.browsesHub, options: [(false, "Terpasang"), (true, "Jelajahi Hugging Face")])
            if !state.pulls.isEmpty {
                SettingsGroup("Unduhan", note: "Unduhan berhenti kalau ThinkU ditutup, dan dilanjutkan dari bagian terakhir saat diunduh lagi.") {
                    ForEach(state.pulls) { PullRow(pull: $0) }
                }
            }
            if state.move != nil || state.moveFailure != nil { MoveRow() }
            if state.browsesHub { HubBrowser() } else { installed }
        }
        .onAppear { state.command(.getServer) }
        .confirmationDialog("Pindahkan model ke folder ini?", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { path in
            Button("Pindahkan") { state.moveModels(to: path) }
        } message: { path in
            Text("\(path)\n\nFile disalin dulu, dan yang lama baru dihapus setelah semuanya berhasil. Ollama berhenti sebentar. Aplikasi lain yang memakai folder lama tidak akan menemukan modelnya lagi.")
        }
        .confirmationDialog("Hapus model ini?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { model in
            Button("Hapus permanen", role: .destructive) { state.command(.deleteModel(name: model.name)) }
        } message: { model in
            Text("“\(model.title)” akan dihapus dari disk dan harus diunduh lagi.")
        }
    }

    @ViewBuilder private var installed: some View {
        if state.models.isEmpty {
            Nothing(icon: "cpu", text: "Belum ada model. Buka “Jelajahi Hugging Face” untuk memilih satu.")
        } else {
            SettingsGroup("\(state.models.count) model · \(Format.file(state.models.reduce(0) { $0 + $1.sizeBytes }))") {
                ForEach(state.models) { row($0) }
            }
        }
        if let folder = state.server?.settings.modelsDir {
            SettingsGroup("Penyimpanan") {
                SettingsRow("Folder model", folder) {
                    Button(action: chooseFolder) { Text("Pindahkan…").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                        .disabled(state.move != nil || state.pulls.contains { $0.failure == nil })
                }
            }
        }
        SettingsGroup("Unduh dengan nama Ollama") {
            HStack(spacing: 10) {
                TextField("Nama model", text: $name, prompt: .hint("qwen3:4b")).field().onSubmit(download)
                Button(action: download) { Text("Unduh").small() }.buttonStyle(Solid()).disabled(typed.isEmpty)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Pilih"
        panel.message = "Pilih atau buat folder untuk menyimpan model."
        if panel.runModal() == .OK, let path = panel.url?.path { target = path }
    }

    private func row(_ model: ModelInfo) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(model.name)
                HStack(spacing: 5) {
                    Text(Format.file(model.sizeBytes)).font(.caption).foregroundStyle(Theme.muted).padding(.trailing, 3)
                    if model.supportsTools { Badge("Alat") } else { Badge("Hanya chat", color: Theme.warning) }
                    if model.supportsVision == true { Badge("Gambar") }
                    if model.supportsThinking { Badge("Berpikir") }
                }
            }
            Spacer()
            if state.selectedModel == model.name {
                Label("Dipakai", systemImage: "checkmark").small().foregroundStyle(Theme.muted)
            } else {
                Button { state.selectedModel = model.name } label: { Text("Pakai").small() }.buttonStyle(Ghost(filled: true, radius: 8))
            }
            TrashButton(help: "Hapus model") { deleting = model }
        }
    }

    private var typed: String { name.trimmingCharacters(in: .whitespaces) }

    private func download() {
        guard !typed.isEmpty else { return }
        state.download(typed)
        name = ""
    }
}

private struct MoveRow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        SettingsGroup("Pindah folder model", note: state.move == nil ? nil : "Menutup ThinkU membatalkan pemindahan; folder lama tetap utuh.") {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) {
                    if let move = state.move {
                        Text(move.target).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(move.target)
                        Spacer()
                        if move.total > 0 {
                            Text("\(Format.file(move.completed)) dari \(Format.file(move.total)) · \(Int((move.fraction ?? 0) * 100))%")
                                .font(.caption).monospacedDigit().foregroundStyle(Theme.muted)
                        }
                        Button { state.cancelMove() } label: { Text("Batalkan").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                    } else if let failure = state.moveFailure {
                        Text(failure).font(.caption).foregroundStyle(Theme.warning).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { state.dismissMoveFailure() } label: { Text("Tutup").small() }.buttonStyle(Ghost(radius: 8))
                    }
                }
                if let move = state.move {
                    ProgressView(value: move.fraction).progressViewStyle(.linear).tint(Theme.ink).accessibilityLabel("Memindahkan model")
                }
            }
        }
    }
}

private struct PullRow: View {
    @Environment(AppState.self) private var state
    let pull: Pull

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(ModelName.short(pull.name)).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(pull.name)
                Spacer()
                if pull.failure == nil {
                    Text(progress).font(.caption).monospacedDigit().foregroundStyle(Theme.muted)
                    Button { state.cancelDownload(pull.name) } label: { Text("Batalkan").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                } else {
                    Button { state.dismissDownload(pull.name) } label: { Text("Tutup").small() }.buttonStyle(Ghost(radius: 8))
                    Button { state.download(pull.name) } label: { Text("Coba lagi").small() }.buttonStyle(Ghost(filled: true, radius: 8))
                }
            }
            if let failure = pull.failure {
                Text(failure).font(.caption).foregroundStyle(Theme.warning).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView(value: pull.completed > 0 && pull.stage == nil ? pull.fraction : nil).progressViewStyle(.linear).tint(Theme.ink)
                    .accessibilityLabel("Unduhan \(pull.name)")
            }
        }
    }

    private var progress: String {
        switch pull.stage {
        case .checking: return "Unduhan selesai. Memeriksa berkas, bisa beberapa menit…"
        case .finishing: return "Menyelesaikan…"
        case nil: break
        }
        guard pull.completed > 0, let fraction = pull.fraction else { return "Menyiapkan…" }
        return "\(Format.file(pull.completed)) dari \(Format.file(pull.total)) · \(Int(fraction * 100))%"
    }
}
