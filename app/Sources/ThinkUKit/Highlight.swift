import Foundation

/// Just enough colouring to read code: comments, strings, numbers and common keywords of most languages.
public enum Highlight {
    public enum Kind: Sendable { case comment, string, number, keyword }

    private static let keywords = """
        as async await break case catch class const continue def default do elif else enum export extends extern false final fn for from \
        func function guard if impl import in interface let loop match mod mut new nil none None null package private protocol pub public \
        raise return self Self static struct super switch this throw throws trait true True False try type typeof use var void where while with yield
        """.split(separator: " ").joined(separator: "|")

    nonisolated(unsafe) private static let pattern = try! Regex(
        "(?<comment>//[^\\n]*|/\\*[\\s\\S]*?\\*/|<!--[\\s\\S]*?-->|#[ !][^\\n]*)"
            + "|(?<string>\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`(?:\\\\.|[^`\\\\])*`)"
            + "|(?<number>\\b\\d[\\w.]*\\b)|(?<keyword>\\b(?:\(keywords))\\b)",
        as: (Substring, comment: Substring?, string: Substring?, number: Substring?, keyword: Substring?).self)

    public static func tokens(in code: String) -> [(range: Range<String.Index>, kind: Kind)] {
        code.matches(of: pattern).map { match in
            let kind: Kind = match.output.comment != nil ? .comment : match.output.string != nil ? .string
                : match.output.number != nil ? .number : .keyword
            return (match.range, kind)
        }
    }
}
