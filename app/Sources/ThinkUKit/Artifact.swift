import Foundation

/// Something the model made that is worth its own place: a page, a drawing, a document or long code.
public struct Artifact: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let language: String
    public let code: String

    public init(id: String, title: String, language: String, code: String) {
        (self.id, self.title, self.language, self.code) = (id, title, language, code)
    }

    public var canPreview: Bool { ["html", "svg", "markdown"].contains(language) }

    static let longCode = 15

    /// `answer` is the number of the answer in the chat; with the block's number it names the artifact.
    public static func find(in text: String, answer: Int) -> [Artifact] {
        var block = 0
        return MarkdownBlocks.parse(text).compactMap { part in
            guard case .code(let language, let code) = part else { return nil }
            block += 1
            return make(language: language, code: code, id: "\(answer)-\(block)")
        }
    }

    public static func make(language: String, code: String, id: String) -> Artifact? {
        var kind = language.split(separator: " ").first.map { $0.lowercased() } ?? ""
        let start = code.prefix(200).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if start.hasPrefix("<!doctype html") || start.hasPrefix("<html") { kind = "html" }
        if start.hasPrefix("<svg") { kind = "svg" }
        if kind == "md" { kind = "markdown" }
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).count
        switch kind {
        case "html": return Artifact(id: id, title: pageTitle(code) ?? "Halaman web", language: kind, code: code)
        case "svg": return Artifact(id: id, title: "Gambar SVG", language: kind, code: code)
        case _ where lines < longCode: return nil
        case "markdown": return Artifact(id: id, title: "Dokumen", language: kind, code: code)
        default: return Artifact(id: id, title: kind.isEmpty ? "Kode" : "Kode \(kind)", language: kind, code: code)
        }
    }

    private static func pageTitle(_ html: String) -> String? {
        guard let open = html.range(of: "<title>", options: .caseInsensitive),
              let close = html.range(of: "</title>", options: .caseInsensitive, range: open.upperBound..<html.endIndex) else { return nil }
        let title = html[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    /// File name suggested when saving.
    public var fileName: String {
        let known = ["markdown": "md", "swift": "swift", "rust": "rs", "python": "py", "javascript": "js", "typescript": "ts",
                     "html": "html", "svg": "svg", "json": "json", "css": "css", "bash": "sh", "sh": "sh", "go": "go"]
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        return "\(safe).\(known[language] ?? (language.isEmpty ? "txt" : language))"
    }
}

/// One file in a unified diff.
public struct FileChange: Identifiable, Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public enum Kind: Sendable { case hunk, same, added, removed }
        public let kind: Kind
        public let text: String
    }
    public let id = UUID()
    public let path: String
    public var lines: [Line] = []
    public var added: Int { lines.count { $0.kind == .added } }
    public var removed: Int { lines.count { $0.kind == .removed } }

    public static func == (a: FileChange, b: FileChange) -> Bool { a.path == b.path && a.lines == b.lines }

    public static func parse(_ patch: String) -> [FileChange] {
        var changes: [FileChange] = []
        var inHunk = false
        var lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last == "" { lines.removeLast() }
        // Lines left in the hunk, so that a removed "-- x" is not taken for a file header.
        var old = 0, new = 0
        for line in lines {
            if inHunk, old > 0 || new > 0, let first = line.first ?? " " as Character?, " +-".contains(first) {
                if first != "+" { old -= 1 }
                if first != "-" { new -= 1 }
                add(.init(kind: first == "+" ? .added : first == "-" ? .removed : .same, text: String(line.dropFirst())))
            } else if line.hasPrefix("+++ ") {
                let path = line.dropFirst(4).split(separator: "\t").first.map(String.init) ?? ""
                changes.append(FileChange(path: path.hasPrefix("b/") ? String(path.dropFirst(2)) : path))
                inHunk = false
            } else if line.hasPrefix("@@"), !changes.isEmpty {
                let counts = line.split(separator: " ").dropFirst().prefix(2).map { part in
                    part.split(separator: ",").dropFirst().first.flatMap { Int($0) } ?? 1
                }
                (old, new) = counts.count == 2 ? (counts[0], counts[1]) : (0, 0)
                inHunk = true
                add(.init(kind: .hunk, text: String(line)))
            }
        }
        func add(_ line: Line) { changes[changes.count - 1].lines.append(line) }
        return changes
    }
}
