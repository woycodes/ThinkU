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
    @State private var choosingExtra = false
    @State private var choosingModel = false
    @State private var addingModel = false
    @State private var choosingEffort = false
    @State private var pasteMonitor: Any?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            if !suggestions.isEmpty { suggestionList }
            VStack(alignment: .leading, spacing: 12) {
                if !state.draftFiles.isEmpty { files }
                editor
                HStack(spacing: 4) {
                    plusButton
                    modelButton.layoutPriority(1)
                    effortButton
                    // Without room the folder is still in the + menu and the history.
                    ViewThatFits(in: .horizontal) { folderChip; Color.clear.frame(width: 0, height: 0) }
                    Spacer(minLength: 0)
                    RAMRing().padding(.trailing, 6)
                    sendButton
                }
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22))
        }
        .foregroundStyle(Theme.ink)
        .onAppear {
            focused = true
            watchPaste()
        }
        .onDisappear { pasteMonitor.map(NSEvent.removeMonitor) }
        .sheet(isPresented: $addingModel) { AddModelView() }
        .task(id: draft) { await refreshSuggestions() }
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(state.draftFiles) { file in
                        AttachmentChip(file: file) { state.draftFiles.removeAll { $0 == file } }
                    }
                }
            }
            .scrollIndicators(.never)
            if state.blindToImages {
                Text("\(state.selectedModel ?? "Model ini") tidak bisa melihat gambar. Pilih model bertanda “gambar”.")
                    .font(.system(size: 12)).foregroundStyle(Theme.warning)
            }
        }
    }

    /// The text editor only takes text, so pictures and files on the clipboard are caught before it.
    private func watchPaste() {
        guard pasteMonitor == nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard focused, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v" else { return event }
            let board = NSPasteboard.general
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !urls.isEmpty {
                Task { await state.attach(urls) }
                return nil
            }
            guard board.string(forType: .string) == nil, let picture = board.data(forType: .png) ?? board.data(forType: .tiff) else { return event }
            Task { await state.attach(picture: picture) }
            return nil
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            // Invisible copy of the draft that gives the editor its height.
            Text(draft + " ").padding(.horizontal, 5).opacity(0).frame(maxWidth: .infinity, alignment: .leading)
            if draft.isEmpty {
                Text("Tulis pesan…  / skill, @ file").foregroundStyle(Theme.muted).padding(.horizontal, 5).allowsHitTesting(false)
            }
            TextEditor(text: $draft)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .focused($focused)
                .onKeyPress(keys: [.return, .tab, .upArrow, .downArrow, .escape], action: key)
        }
        .font(.system(size: 15))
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
                .prefix(8)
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
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button { choose(suggestion) } label: {
                    HStack(spacing: 12) {
                        Text(suggestion.title).fontWeight(.medium)
                        Text(suggestion.detail).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.muted)
                        Spacer()
                    }
                    .chip()
                }
                .buttonStyle(Ghost(filled: index == highlighted))
            }
        }
        .card()
    }

    /// One line of a popover list.
    private func option(_ title: String, detail: String? = nil, icon: String? = nil, checked: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon).frame(width: 18) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                }
                Spacer()
                if checked { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .buttonStyle(Ghost(radius: 8))
    }

    private var plusButton: some View {
        Button { choosingExtra.toggle() } label: {
            Image(systemName: "plus").font(.system(size: 15)).frame(width: 34, height: 34)
        }
        .buttonStyle(Ghost(filled: true))
        .help("Lampiran, folder kerja, dan skill")
        .accessibilityLabel("Tambah")
        .popover(isPresented: $choosingExtra, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                option("Lampirkan gambar atau dokumen…", icon: "paperclip") { choosingExtra = false; chooseFiles() }
                option("Pilih folder kerja…", icon: "folder") { choosingExtra = false; chooseFolder() }
                    .disabled(state.isRunning)
                if let folder = state.currentChat?.workdir {
                    option("Lepas folder kerja", detail: folder, icon: "folder.badge.minus") { choosingExtra = false; setFolder(nil) }
                        .disabled(state.isRunning)
                }
                ForEach(state.skills.filter(\.enabled)) { skill in
                    option("/\(skill.name)", detail: skill.description, icon: "wand.and.stars") {
                        draft = "/\(skill.name) " + draft
                        choosingExtra = false
                        focused = true
                    }
                }
                option("Kelola skill…", icon: "gearshape") { choosingExtra = false; showSettings = true }
            }
            .menu(width: 280)
        }
    }

    private var modelButton: some View {
        Button { choosingModel.toggle() } label: {
            HStack(spacing: 5) {
                Text(state.selectedModel ?? "Belum ada model").lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
            }
            .font(.system(size: 13))
            .chip()
        }
        .buttonStyle(Ghost())
        .popover(isPresented: $choosingModel, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(state.models) { model in
                    option(model.name, detail: tags(model), checked: state.selectedModel == model.name) {
                        state.selectedModel = model.name
                        choosingModel = false
                    }
                }
                Divider().padding(.vertical, 4)
                option("Tambah model…", icon: "arrow.down.circle") { choosingModel = false; addingModel = true }
                option("Muat ulang daftar", icon: "arrow.clockwise") { state.command(.listModels) }
            }
            .menu(width: 280)
        }
    }

    private func tags(_ model: ModelInfo) -> String {
        var tags = [ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file)]
        if model.supportsThinking { tags.append("berpikir") }
        if model.supportsVision == true { tags.append("gambar") }
        tags.append(model.supportsTools ? "tools" : "hanya chat")
        return tags.joined(separator: " · ")
    }

    private var effortButton: some View {
        @Bindable var state = state
        let locked = state.currentModel?.alwaysThinks == true
        let thinks = state.currentModel?.supportsThinking != false
        return Button { choosingEffort.toggle() } label: {
            Text(state.effort.title).font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize().chip()
        }
        .buttonStyle(Ghost())
        .help("Seberapa keras AI bekerja")
        .accessibilityLabel("Effort")
        .accessibilityValue(state.effort.title)
        .popover(isPresented: $choosingEffort, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Effort.allCases, id: \.self) { effort in
                    option(effort.title, detail: effort.detail, checked: state.effort == effort) {
                        state.effort = effort
                        choosingEffort = false
                    }
                }
                Divider().padding(.vertical, 4)
                Group {
                    Toggle("Berpikir sebelum menjawab", isOn: locked ? .constant(true) : thinks ? $state.think : .constant(false))
                        .disabled(locked || !thinks)
                        .help(locked ? "Model ini selalu berpikir." : thinks ? "Matikan agar jawaban lebih cepat." : "Model ini tidak bisa berpikir.")
                    Toggle("Tampilkan proses berpikir", isOn: $state.showsProcess)
                }
                .toggleStyle(Switch())
                .padding(.horizontal, 10).frame(height: 32)
            }
            .menu(width: 290)
        }
    }

    @ViewBuilder private var folderChip: some View {
        if let folder = state.currentChat?.workdir {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text((folder as NSString).lastPathComponent).lineLimit(1).fixedSize()
                Button { setFolder(nil) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18) }
                    .buttonStyle(Ghost(radius: 6))
                    .disabled(state.isRunning)
                    .accessibilityLabel("Lepas folder kerja")
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.muted)
            .chip()
            .help(folder)
        }
    }

    private var sendButton: some View {
        Group {
            if state.isRunning {
                Button { state.stop() } label: { Image(systemName: "stop.fill").frame(width: 34, height: 34) }
                    .help("Hentikan")
                    .accessibilityLabel("Hentikan")
            } else {
                Button(action: send) { Image(systemName: "arrow.up").font(.system(size: 14, weight: .semibold)).frame(width: 34, height: 34) }
                    .help("Kirim")
                    .accessibilityLabel("Kirim")
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.draftFiles.isEmpty || state.selectedModel == nil || state.blindToImages)
            }
        }
        .buttonStyle(Solid())
    }

    private func send() {
        guard !state.isRunning, state.selectedModel != nil, state.currentChat != nil, !state.blindToImages else { return }
        state.send(text: draft)
        draft = ""
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Lampirkan"
        if panel.runModal() == .OK {
            let urls = panel.urls
            Task { await state.attach(urls) }
        }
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
                .foregroundStyle(Theme.muted)
            TextField("nama:tag", text: $name).onSubmit(pull)
            if let pull = state.pull {
                ProgressView(value: pull.total > 0 ? min(1, Double(pull.completed) / Double(pull.total)) : nil)
                Text("\(pull.name): \(pull.status)").font(.caption)
            }
            if let banner = state.errorBanner { Text(banner.message).foregroundStyle(Theme.warning) }
            HStack {
                Spacer()
                Button { dismiss() } label: { Text("Tutup").chip() }.buttonStyle(Ghost(filled: true))
                Button(action: pull) { Text("Unduh").chip() }.buttonStyle(Solid())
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

private extension Effort {
    var detail: String {
        switch self {
        case .low: "Cepat dan singkat, sampai 10 langkah"
        case .medium: "Seimbang, sampai 25 langkah"
        case .high: "Teliti, sampai 50 langkah"
        case .extra: "Mendalam, sampai 100 langkah"
        case .max: "Usaha penuh, sampai 200 langkah"
        }
    }
}

/// A switch at the right edge of its row.
private struct Switch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Theme.muted)
        }
    }
}
