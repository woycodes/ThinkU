import Foundation
import Testing
@testable import ThinkUKit

@Test func findsTheTokenBeingTyped() {
    #expect(PromptToken.current(in: "/ra") == .skill("ra"))
    #expect(PromptToken.current(in: "baca @src/ma") == .file("src/ma"))
    #expect(PromptToken.current(in: "a/b") == nil)
    #expect(PromptToken.current(in: "x /ra") == nil)
    #expect(PromptToken.current(in: "surel@x") == nil)
    #expect(PromptToken.current(in: "@a b") == nil)
    #expect(PromptToken.replacing(in: "baca @ma", with: "@src/main.rs") == "baca @src/main.rs ")
}

@Test func listsMatchingFilesAndSkipsBuildFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    for path in ["src/main.rs", "src/lib.rs", "target/main.o", ".git/main"] {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
    }
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(FileIndex.matches(in: root.path, query: "main") == ["src/main.rs"])
    #expect(FileIndex.matches(in: root.path, query: "").count == 2)
}

@Test func systemMemoryIsPlausible() {
    let memory = SystemMemory.read()
    #expect(memory.total > 0 && memory.used > 0 && memory.used <= memory.total)
}
