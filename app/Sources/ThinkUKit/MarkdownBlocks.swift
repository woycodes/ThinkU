public enum MarkdownBlocks {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case heading(level: Int, text: String)
        case item(marker: String, text: String, indent: Int)
        case code(language: String, text: String)
    }

    /// Block structure only; inline styles are left to `AttributedString`.
    public static func parse(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [Substring] = []
        var fence: (mark: String, language: String, lines: [Substring])?

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }

        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if let open = fence {
                if trimmed.hasPrefix(open.mark), trimmed.allSatisfy({ $0 == open.mark.first || $0 == " " }) {
                    blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
                    fence = nil
                } else {
                    fence?.lines.append(line)
                }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flush()
                let mark = String(trimmed.prefix { $0 == trimmed.first })
                fence = (mark, trimmed.dropFirst(mark.count).trimmingSpaces(), [])
            } else if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if let (marker, text) = listItem(trimmed) {
                flush()
                blocks.append(.item(marker: marker, text: text, indent: (line.count - trimmed.count) / 2))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        if let open = fence { blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n"))) }
        return blocks
    }

    private static func heading(_ line: Substring) -> Block? {
        let level = line.prefix { $0 == "#" }.count
        let rest = line.dropFirst(level)
        guard (1...6).contains(level), rest.first == " " else { return nil }
        return .heading(level: level, text: rest.trimmingSpaces())
    }

    private static func listItem(_ line: Substring) -> (String, String)? {
        if let first = line.first, "-*+".contains(first), line.dropFirst().first == " " {
            return ("•", line.dropFirst(2).trimmingSpaces())
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        let rest = line.dropFirst(digits.count)
        guard !digits.isEmpty, rest.hasPrefix(". ") else { return nil }
        return ("\(digits).", rest.dropFirst(2).trimmingSpaces())
    }
}

private extension Substring {
    func trimmingSpaces() -> String {
        var s = drop { $0 == " " }
        while s.last == " " || s.last == "\r" { s = s.dropLast() }
        return String(s)
    }
}
