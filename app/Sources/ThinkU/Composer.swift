import AppKit
import SwiftUI
import ThinkUKit

struct Composer: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool
    @State private var draft = ""
    @State private var addingModel = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                // Invisible copy of the draft that gives the editor its height.
                Text(draft + " ").padding(.horizontal, 5).opacity(0).frame(maxWidth: .infinity, alignment: .leading)
                if draft.isEmpty {
                    Text("Tulis pesan…").foregroundStyle(.tertiary).padding(.horizontal, 5).allowsHitTesting(false)
                }
                TextEditor(text: $draft)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .focused($focused)
                    .onKeyPress(keys: [.return]) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        send()
                        return .handled
                    }
            }
            .font(.system(size: 14))
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                plusMenu
                Spacer()
                modelMenu
                if state.isRunning {
                    button("stop.fill", help: "Hentikan") { state.stop() }
                } else {
                    button("arrow.up", help: "Kirim", action: send)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.selectedModel == nil)
                }
            }
        }
        .card()
        .onAppear { focused = true }
        .sheet(isPresented: $addingModel) { AddModelView() }
    }

    private func send() {
        guard !state.isRunning, state.selectedModel != nil, state.currentChat != nil else { return }
        state.send(text: draft)
        draft = ""
    }

    private func button(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).fontWeight(.bold).frame(width: 18, height: 18)
        }
        .buttonStyle(.borderedProminent)
        .help(help)
    }

    private var plusMenu: some View {
        Menu {
            Button("Pilih folder kerja…", action: chooseFolder).disabled(state.isRunning)
            if state.currentChat?.workdir != nil {
                Button("Lepas folder kerja") { setFolder(nil) }.disabled(state.isRunning)
            }
            Divider()
            ForEach(state.skills.filter(\.enabled)) { skill in
                Button("/\(skill.name)") { draft = "/\(skill.name) " + draft; focused = true }
            }
            Button("Kelola skill…") { showSettings = true }
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var modelMenu: some View {
        Menu {
            ForEach(state.models) { model in
                Toggle(isOn: Binding(get: { state.selectedModel == model.name }, set: { _ in state.selectedModel = model.name })) {
                    let size = ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file)
                    Text("\(model.name)  ·  \(size)\(model.supportsTools ? "" : "  ·  hanya chat")")
                }
            }
            Divider()
            Button("Tambah model…") { addingModel = true }
            Button("Muat ulang daftar") { state.command(.listModels) }
        } label: {
            Text(state.selectedModel ?? "Belum ada model")
                + Text(state.currentModel?.supportsTools == false ? " · hanya chat" : "")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Pakai folder ini"
        if panel.runModal() == .OK { setFolder(panel.url?.path) }
    }

    private func setFolder(_ path: String?) {
        if let id = state.currentChat?.id { state.command(.setWorkdir(chatId: id, path: path)) }
    }
}

struct AddModelView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tambah model").font(.headline)
            Text("Ketik nama model Ollama, misalnya qwen3:4b. Ukurannya bisa beberapa GB.")
                .foregroundStyle(.secondary)
            TextField("nama:tag", text: $name).onSubmit(pull)
            if let pull = state.pull {
                ProgressView(value: pull.total > 0 ? min(1, Double(pull.completed) / Double(pull.total)) : nil)
                Text("\(pull.name): \(pull.status)").font(.caption)
            }
            if let banner = state.errorBanner { Text(banner.message).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Tutup") { dismiss() }
                Button("Unduh", action: pull).buttonStyle(.borderedProminent)
                    .disabled(name.isEmpty || state.pull != nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func pull() {
        let name = name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty, state.pull == nil { state.command(.pullModel(name: name)) }
    }
}
