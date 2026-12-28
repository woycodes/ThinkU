import AppKit
import SwiftUI
import ThinkUKit

struct MessageView: View {
    let item: ChatItem
    var live = false

    var body: some View {
        switch item.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: 80)
                Text(text).textSelection(.enabled)
                    .font(.system(size: 14))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
            }
        case .trace(let trace):
            ThoughtLine(trace: trace, live: live)
        case .answer(let text, let stats):
            VStack(alignment: .leading, spacing: 6) {
                MarkdownText(source: text).font(.system(size: 14)).lineSpacing(4)
                if let stats {
                    Text(Format.footer(stats)).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
        }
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
