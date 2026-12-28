import AppKit
import SwiftUI
import ThinkUKit

/// Code and results beside the chat: what the model made, what it changed, and the work folder's files.
struct SidePanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                tab(.artifacts, "Artifacts")
                tab(.changes, "Perubahan")
                tab(.files, "File")
                Spacer()
                Button { state.panel = nil } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted).frame(width: 28, height: 28) }
                    .buttonStyle(Ghost(radius: 8))
                    .help("Tutup panel")
                    .accessibilityLabel("Tutup panel")
            }
            .padding(.horizontal, 10)
            .frame(height: 48)
            switch state.panel ?? .artifacts {
            case .artifacts: ArtifactsPane()
            case .changes: ChangesPane()
            case .files: FilesPane().id(state.currentChat?.workdir)
            }
        }
        .foregroundStyle(Theme.ink)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.sidebar)
    }

    private func tab(_ tab: PanelTab, _ name: String) -> some View {
        let selected = state.panel == tab
        return Button { state.panel = tab } label: {
            Text(name).font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Theme.ink : Theme.muted)
                .padding(.horizontal, 10).frame(height: 28)
        }
        .buttonStyle(Ghost(filled: selected, radius: 8))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct EmptyPane: View {
    let icon: String
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 24))
            Text(text).font(.system(size: 13)).multilineTextAlignment(.center)
        }
        .foregroundStyle(Theme.muted)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ArtifactsPane: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let artifact = state.artifact {
            let all = state.artifacts
            VStack(spacing: 0) {
                if all.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 4) {
                            ForEach(all) { one in
                                Button { state.show(one) } label: {
                                    Text(one.title).font(.system(size: 12)).lineLimit(1).frame(maxWidth: 160)
                                        .foregroundStyle(one.id == artifact.id ? Theme.ink : Theme.muted)
                                        .padding(.horizontal, 10).frame(height: 26)
                                }
                                .buttonStyle(Ghost(filled: one.id == artifact.id, radius: 7))
                            }
                        }
                        .padding(.horizontal, 10).padding(.bottom, 8)
                    }
                    .scrollIndicators(.never)
                }
                ArtifactView(artifact: artifact).id(artifact.id)
            }
        } else {
            EmptyPane(icon: "sparkles.rectangle.stack", text: "Halaman web, gambar SVG, dan kode panjang buatan AI tampil di sini.")
        }
    }
}

/// One artifact, or a file: the page itself or its code.
private struct ArtifactView: View {
    let artifact: Artifact
    @State private var showsCode = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(artifact.title).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if artifact.canPreview {
                    Button { showsCode.toggle() } label: {
                        Text(showsCode ? "Lihat hasil" : "Lihat kode").font(.system(size: 12)).padding(.horizontal, 9).frame(height: 26)
                    }
                    .buttonStyle(Ghost(filled: true, radius: 7))
                }
                CopyButton(text: artifact.code)
                Button(action: save) { Image(systemName: "square.and.arrow.down").font(.system(size: 12)).frame(width: 26, height: 26) }
                    .buttonStyle(Ghost(radius: 7))
                    .foregroundStyle(Theme.muted)
                    .help("Simpan sebagai file")
                    .accessibilityLabel("Simpan sebagai file")
            }
            .padding(.leading, 16).padding(.trailing, 10).padding(.bottom, 8)
            Rectangle().fill(Theme.border).frame(height: 1)
            if artifact.canPreview, !showsCode { preview } else { CodeView(code: artifact.code) }
        }
    }

    @ViewBuilder private var preview: some View {
        if artifact.language == "markdown" {
            ScrollView {
                MarkdownText(source: artifact.code).font(.system(size: 14)).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        } else {
            WebPreview(html: artifact.language == "svg" ? svgPage : artifact.code)
        }
    }

    private var svgPage: String {
        "<!doctype html><style>body{margin:0;height:100vh;display:grid;place-items:center;background:#fff}svg{max-width:100%;max-height:100vh}</style>" + artifact.code
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = artifact.fileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try artifact.code.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
    }
}

/// Code with line numbers that can be selected as one text.
struct CodeView: View {
    let code: String

    var body: some View {
        let lines = code.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        ScrollView([.horizontal, .vertical]) {
            HStack(alignment: .top, spacing: 14) {
                Text((1...lines).map(String.init).joined(separator: "\n"))
                    .foregroundStyle(.tertiary).multilineTextAlignment(.trailing)
                    .accessibilityHidden(true)
                Text(CodeColors.apply(code)).textSelection(.enabled).fixedSize()
            }
            .font(.system(size: 12, design: .monospaced)).lineSpacing(3)
            .padding(14)
        }
        .defaultScrollAnchor(.topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

enum CodeColors {
    static func apply(_ code: String) -> AttributedString {
        // Colouring very long files would make scrolling stutter.
        guard code.utf8.count < 60_000 else { return AttributedString(code) }
        var result = AttributedString()
        var end = code.startIndex
        for token in Highlight.tokens(in: code) {
            result += AttributedString(code[end..<token.range.lowerBound])
            var part = AttributedString(code[token.range])
            part.foregroundColor = switch token.kind {
            case .comment: Theme.muted
            case .string: Theme.codeString
            case .number: Theme.codeNumber
            case .keyword: Theme.codeKeyword
            }
            result += part
            end = token.range.upperBound
        }
        return result + AttributedString(code[end...])
    }
}

private struct ChangesPane: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let changes = state.changes
        if changes.isEmpty {
            EmptyPane(icon: "plus.forwardslash.minus", text: "File yang diubah AI dalam chat ini tampil di sini.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, change in ChangeCard(change: change) }
                }
                .padding(.horizontal, 12).padding(.bottom, 16)
            }
        }
    }
}

private struct ChangeCard: View {
    let change: FileChange
    @State private var open = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(change.path).lineLimit(1).truncationMode(.head)
                    Spacer()
                    Text("+\(change.added)").foregroundStyle(Theme.added)
                    Text("−\(change.removed)").foregroundStyle(Theme.removed)
                }
                .font(.system(size: 12, weight: .medium)).monospacedDigit()
                .padding(.horizontal, 12).frame(height: 34)
            }
            .buttonStyle(Ghost(radius: 10))
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in row(line) }
                }
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(.bottom, 8)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func row(_ line: FileChange.Line) -> some View {
        if line.kind == .hunk {
            Text(line.text).foregroundStyle(.tertiary).padding(.horizontal, 12).padding(.vertical, 4)
        } else {
            HStack(alignment: .top, spacing: 8) {
                Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")
                    .foregroundStyle(line.kind == .added ? Theme.added : Theme.removed)
                Text(line.text.isEmpty ? " " : line.text).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12).padding(.vertical, 1)
            .background(line.kind == .added ? Theme.added.opacity(0.13) : line.kind == .removed ? Theme.removed.opacity(0.13) : .clear)
        }
    }
}

private struct FilesPane: View {
    @Environment(AppState.self) private var state
    @State private var expanded: Set<String> = []
    @State private var file: URL?

    private struct Entry: Identifiable {
        let url: URL
        let isFolder: Bool
        let depth: Int
        var id: String { url.path }
    }

    var body: some View {
        if let folder = state.currentChat?.workdir {
            if let file {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Button { self.file = nil } label: {
                            Label("Semua file", systemImage: "chevron.left").font(.system(size: 12)).padding(.horizontal, 8).frame(height: 26)
                        }
                        .buttonStyle(Ghost(radius: 7))
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                            Text("Tampilkan di Finder").font(.system(size: 12)).padding(.horizontal, 8).frame(height: 26)
                        }
                        .buttonStyle(Ghost(radius: 7))
                    }
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 8).padding(.bottom, 6)
                    // Shown again when the agent may have changed it.
                    FileViewer(url: file).id("\(file.path) \(state.changes.count) \(state.isRunning)")
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries(of: URL(fileURLWithPath: folder), depth: 0)) { row($0) }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 12)
                }
                .id(state.isRunning)
            }
        } else {
            EmptyPane(icon: "folder", text: "Pilih folder kerja lewat tombol + untuk melihat filenya di sini.")
        }
    }

    private func row(_ entry: Entry) -> some View {
        Button {
            if entry.isFolder { expanded.formSymmetricDifference([entry.id]) } else { file = entry.url }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(expanded.contains(entry.id) ? 90 : 0))
                    .opacity(entry.isFolder ? 1 : 0)
                Image(systemName: entry.isFolder ? "folder" : "doc.text").frame(width: 16)
                Text(entry.url.lastPathComponent).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13)).foregroundStyle(Theme.muted)
            .padding(.leading, CGFloat(entry.depth) * 16 + 6).frame(height: 28)
        }
        .buttonStyle(Ghost(radius: 7))
    }

    private func entries(of folder: URL, depth: Int) -> [Entry] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return found
            .map { Entry(url: $0, isFolder: (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false, depth: depth) }
            .sorted { ($0.isFolder ? 0 : 1, $0.url.lastPathComponent.lowercased()) < ($1.isFolder ? 0 : 1, $1.url.lastPathComponent.lowercased()) }
            .flatMap { entry in
                [entry] + (entry.isFolder && expanded.contains(entry.id) ? entries(of: entry.url, depth: depth + 1) : [])
            }
    }
}

private struct FileViewer: View {
    let url: URL

    var body: some View {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        if size > 1_000_000 {
            EmptyPane(icon: "doc", text: "File ini terlalu besar untuk ditampilkan.")
        } else if let data = try? Data(contentsOf: url), !data.contains(0), let text = String(data: data, encoding: .utf8) {
            let kind = url.pathExtension.lowercased()
            ArtifactView(artifact: Artifact(id: url.path, title: url.lastPathComponent,
                                            language: ["md": "markdown", "htm": "html"][kind] ?? kind, code: text))
        } else if let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit().padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyPane(icon: "doc", text: "File ini bukan teks atau gambar.")
        }
    }
}
