import AppKit
import SwiftUI
import ThinkUKit

private struct Suggestion: Identifiable, Equatable {
    let title: String
    let detail: String
    let insert: String
    var id: String { insert }
}

struct PromptBar: View {
    @Environment(AppState.self) private var state
    @Binding var showSettings: Bool
    @State private var draft = ""
    @State private var suggestions: [Suggestion] = []
    @State private var highlighted = 0
    @State private var choosingModel = false
    @State private var addingModel = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 6) {
            if !suggestions.isEmpty { suggestionList }
            VStack(alignment: .leading, spacing: 10) {
                editor
                HStack(spacing: 8) {
                    plusMenu
                    modelButton
                    engineMenu
                    thinkButton
                    Spacer()
                    RAMRing()
                    sendButton
                }
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Theme.border))
        }
        .onAppear { focused = true }
        .sheet(isPresented: $addingModel) { AddModelView() }
        .task(id: draft) { await refreshSuggestions() }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            // Invisible copy of the draft that gives the editor its height.
            Text(draft + " ").padding(.horizontal, 5).opacity(0).frame(maxWidth: .infinity, alignment: .leading)
            if draft.isEmpty {
                Text("Tulis pesan…  / skill, @ file").foregroundStyle(.tertiary).padding(.horizontal, 5).allowsHitTesting(false)
            }
            TextEditor(text: $draft)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($focused)
                .onKeyPress(keys: [.return, .tab, .upArrow, .downArrow, .escape], action: key)
        }
        .font(.system(size: 14))
        .frame(maxHeight: 200)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        if !suggestions.isEmpty {
            switch press.key {
            case .upArrow: highlighted = max(0, highlighted - 1)
            case .downArrow: highlighted = min(suggestions.count - 1, highlighted + 1)
            case .escape: suggestions = []
            default: choose(suggestions[min(highlighted, suggestions.count - 1)])
            }
            return .handled
        }
        if press.key == .return && !press.modifiers.contains(.shift) {
            send()
            return .handled
        }
        return .ignored
    }

    private func refreshSuggestions() async {
        highlighted = 0
        switch PromptToken.current(in: draft) {
        case .skill(let query):
            suggestions = state.skills
                .filter { $0.enabled && (query.isEmpty || $0.name.hasPrefix(query)) }
                .map { Suggestion(title: "/\($0.name)", detail: $0.description, insert: "/\($0.name)") }
        case .file(let query):
            guard let folder = state.currentChat?.workdir else {
                suggestions = []
                return
            }
            let found = await Task.detached { FileIndex.matches(in: folder, query: query) }.value
            if !Task.isCancelled {
                suggestions = found.map { Suggestion(title: ($0 as NSString).lastPathComponent, detail: $0, insert: "@\($0)") }
            }
        case nil:
            suggestions = []
        }
    }

    private func choose(_ suggestion: Suggestion) {
        draft = PromptToken.replacing(in: draft, with: suggestion.insert)
        suggestions = []
        focused = true
    }

    private var suggestionList: some View {
        VStack(spacing: 2) {
            ForEach(Array(suggestions.prefix(8).enumerated()), id: \.element.id) { index, suggestion in
                Button { choose(suggestion) } label: {
                    HStack(spacing: 12) {
                        Text(suggestion.title).fontWeight(.medium)
                        Text(suggestion.detail).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(index == highlighted ? Theme.bubble : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.border))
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
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Folder kerja dan skill")
    }

    private var modelButton: some View {
        Button { choosingModel.toggle() } label: {
            HStack(spacing: 4) {
                Text(state.selectedModel ?? "Belum ada model")
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .popover(isPresented: $choosingModel, arrowEdge: .top) { modelList }
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(state.models) { model in
                Button {
                    state.selectedModel = model.name
                    choosingModel = false
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(model.name).fontWeight(.medium)
                            Text(tags(model)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if state.selectedModel == model.name { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                    }
                    .padding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider()
            Button("Tambah model…") { choosingModel = false; addingModel = true }.buttonStyle(.plain).padding(8)
            Button("Muat ulang daftar") { state.command(.listModels) }.buttonStyle(.plain).padding(8)
        }
        .padding(8)
        .frame(width: 280)
    }

    private func tags(_ model: ModelInfo) -> String {
        var tags = [ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file)]
        if model.supportsThinking { tags.append("berpikir") }
        tags.append(model.supportsTools ? "tools" : "hanya chat")
        return tags.joined(separator: " · ")
    }

    private var engineMenu: some View {
        @Bindable var state = state
        return Menu {
            Picker("Mesin", selection: $state.engine) {
                Text("ThinkU").tag("thinku")
                Text("Claude Code").tag("claude")
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(state.engine == "claude" ? "Claude Code" : "ThinkU")
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(state.isRunning)
        .help("Mesin agent. Riwayat tidak dibagi antar mesin.")
    }

    private var thinkButton: some View {
        let locked = state.currentModel?.alwaysThinks == true
        let on = locked || (state.think && state.currentModel?.supportsThinking != false)
        return Button { state.think.toggle() } label: {
            Label("Berpikir", systemImage: "sparkle").foregroundStyle(on ? Theme.yellow : .secondary)
        }
        .disabled(locked || state.currentModel?.supportsThinking == false)
        .help(locked ? "Model ini selalu berpikir, tidak bisa dimatikan." : on ? "Mode berpikir aktif. Matikan agar jawaban lebih cepat." : "Mode berpikir mati")
        .accessibilityValue(on ? "aktif" : "mati")
    }

    private var sendButton: some View {
        Group {
            if state.isRunning {
                Button { state.stop() } label: { Image(systemName: "stop.fill").frame(width: 18, height: 18) }
                    .help("Hentikan")
            } else {
                Button(action: send) { Image(systemName: "arrow.up").fontWeight(.bold).frame(width: 18, height: 18) }
                    .help("Kirim")
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.selectedModel == nil)
            }
        }
        .buttonStyle(.borderedProminent)
    }

    private func send() {
        guard !state.isRunning, state.selectedModel != nil, state.currentChat != nil else { return }
        state.send(text: draft)
        draft = ""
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
