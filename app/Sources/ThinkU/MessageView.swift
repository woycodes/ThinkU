import AppKit
import SwiftUI
import ThinkUKit

struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square").font(.system(size: 12)).frame(width: 26, height: 26)
        }
        .buttonStyle(Ghost(radius: 7))
        .foregroundStyle(Theme.muted)
        .help(copied ? "Tersalin" : "Salin teks")
        .accessibilityLabel(copied ? "Tersalin" : "Salin teks")
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

struct AttachmentChip: View {
    let file: Attachment
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            if file.isImage, let image = file.contents.flatMap(NSImage.init(data:)) {
                Image(nsImage: image).resizable().scaledToFill().frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: file.isImage ? "photo" : "doc.text").frame(width: 20)
            }
            Text(file.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
            if let remove {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18) }
                    .buttonStyle(Ghost(radius: 6))
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel("Lepas \(file.name)")
            }
        }
        .padding(.horizontal, 8).frame(height: 44)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct MessageView: View {
    @Environment(AppState.self) private var state
    let item: ChatItem
    var live = false

    var body: some View {
        switch item.kind {
        case .user(let text, let files):
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(files) { AttachmentChip(file: $0) }
                Text(text).textSelection(.enabled)
                    .font(.system(size: 14))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
                CopyButton(text: text)
            }
            .padding(.leading, 80)
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .trace(let trace):
            // A subagent may still be at work above the newest answer.
            let working = live || (state.isRunning && !trace.finished)
            if working || state.showsProcess { ThoughtLine(trace: trace, live: working) }
        case .answer(let text, let stats):
            VStack(alignment: .leading, spacing: 6) {
                MarkdownText(source: text, answer: state.answerNumber(item), live: live).font(.system(size: 14)).lineSpacing(4)
                if !live {
                    HStack(spacing: 6) {
                        CopyButton(text: text).padding(.leading, -7)
                        if let stats { Text(Format.footer(stats)).font(.caption).monospacedDigit().foregroundStyle(.tertiary) }
                    }
                }
            }
        }
    }
}

struct MarkdownText: View {
    let source: String
    /// Number of the answer this is; without it, code is never offered as an artifact.
    var answer: Int?
    /// Still being written.
    var live = false

    var body: some View {
        let blocks = MarkdownBlocks.parse(source)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .paragraph(let text):
                    inline(text)
                case .heading(let level, let text):
                    inline(text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                case .item(let marker, let text, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker).foregroundStyle(.secondary)
                        inline(text)
                    }
                    .padding(.leading, CGFloat(indent) * 16)
                case .code(let language, let text):
                    let number = blocks[...index].count { if case .code = $0 { true } else { false } }
                    if let answer, let artifact = Artifact.make(language: language, code: text, id: "\(answer)-\(number)") {
                        ArtifactCard(artifact: artifact, writing: live && index == blocks.count - 1)
                    } else {
                        CodeBlock(language: language, code: text)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
    }
}

/// Stands for an artifact in the chat; the panel shows it.
private struct ArtifactCard: View {
    @Environment(AppState.self) private var state
    let artifact: Artifact
    let writing: Bool

    var body: some View {
        Button { state.show(artifact) } label: {
            HStack(spacing: 12) {
                Image(systemName: artifact.canPreview ? "macwindow" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 15)).frame(width: 36, height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text("\(lines) baris\(writing ? " · sedang ditulis…" : "")")
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
                }
                Spacer()
                if writing { ProgressView().controlSize(.small) } else {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                }
            }
            .padding(10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(Ghost(radius: 14))
        .frame(maxWidth: 420)
        .help("Buka di panel")
    }

    private var lines: Int { artifact.code.reduce(1) { $1 == "\n" ? $0 + 1 : $0 } }
}

private struct CodeBlock: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language).foregroundStyle(.secondary)
                Spacer()
                CopyButton(text: code)
            }
            .font(.caption)
            .padding(.leading, 12).padding(.trailing, 6).padding(.top, 4)
            ScrollView(.horizontal) {
                Text(CodeColors.apply(code)).font(.system(size: 12, design: .monospaced)).lineSpacing(3).padding(12).padding(.top, -6)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}
