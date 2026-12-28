import AppKit
import SwiftUI
import ThinkUKit

struct MessageView: View {
    let item: ChatItem

    var body: some View {
        switch item.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: 80)
                Text(text).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 16))
            }
        case .assistant(let text, let thinking):
            VStack(alignment: .leading, spacing: 10) {
                if !thinking.isEmpty { Thinking(text: thinking) }
                MarkdownText(source: text)
            }
        case .tool(_, let summary, let output, let ok):
            ToolRow(summary: summary, output: output, ok: ok)
        }
    }
}

private struct Thinking: View {
    let text: String

    var body: some View {
        DisclosureGroup("Proses berpikir") {
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

private struct ToolRow: View {
    let summary: String
    let output: String?
    let ok: Bool

    var body: some View {
        DisclosureGroup {
            ScrollView {
                Text(output ?? "Sedang berjalan…").font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 200)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: output == nil ? "circle.dotted" : ok ? "checkmark.circle" : "xmark.circle")
                    .foregroundStyle(ok ? Theme.accent : .orange)
                Text(summary).lineLimit(1).truncationMode(.middle)
            }
            .font(.callout)
        }
        .foregroundStyle(.secondary)
    }
}

struct MarkdownText: View {
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownBlocks.parse(source).enumerated()), id: \.offset) { _, block in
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
                    CodeBlock(language: language, code: text)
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

private struct CodeBlock: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language).foregroundStyle(.secondary)
                Spacer()
                Button(copied ? "Tersalin" : "Salin") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                }
                .buttonStyle(.plain)
            }
            .font(.caption)
            .padding(.horizontal, 12).padding(.top, 8)
            ScrollView(.horizontal) {
                Text(code).font(.system(.callout, design: .monospaced)).padding(12)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
    }
}
