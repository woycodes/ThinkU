import Testing
@testable import ThinkUKit

@Test func parsesCodeFencesIncludingUnclosed() {
    let text = "# Judul\n\nhalo\ndunia\n- a\n2. b\n```rust\nfn x() {}\n\n# bukan judul\n```\n```\nbelum ditutup"
    #expect(MarkdownBlocks.parse(text) == [
        .heading(level: 1, text: "Judul"),
        .paragraph("halo\ndunia"),
        .item(marker: "•", text: "a", indent: 0),
        .item(marker: "2.", text: "b", indent: 0),
        .code(language: "rust", text: "fn x() {}\n\n# bukan judul"),
        .code(language: "", text: "belum ditutup"),
    ])
}
