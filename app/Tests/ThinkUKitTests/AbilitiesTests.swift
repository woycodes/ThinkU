import AppKit
import Foundation
import PDFKit
import Testing
@testable import ThinkUKit

private func summaries(_ rows: [(String, String?)]) throws -> [ChatSummary] {
    let list = rows.enumerated().map { i, row in
        #"{"id":"\#(row.0)","title":"\#(row.0)","updated_at":\#(100 - i),"workdir":\#(row.1.map { "\"\($0)\"" } ?? "null")}"#
    }
    guard case .chats(let chats) = try event(#"{"type":"chats","chats":[\#(list.joined(separator: ","))]}"#) else { return [] }
    return chats
}

@Test func chatsBranchFromTheirFolder() throws {
    let chats = try summaries([("1", "/a/web"), ("2", nil), ("3", "/a/web"), ("4", "/b/web"), ("5", "/b/api")])
    let folders = ChatFolder.group(chats)
    // Newest folder first; the same name twice is told apart by its parent.
    #expect(folders.map(\.name) == ["web (a)", "Tanpa folder", "web (b)", "api"])
    #expect(folders.map { $0.chats.map(\.id) } == [["1", "3"], ["2"], ["4"], ["5"]])
    #expect(folders.map(\.path) == ["/a/web", nil, "/b/web", "/b/api"])
}

@Test func completePagesAndLongCodeBecomeArtifacts() {
    let long = (1...20).map { "let x\($0) = \($0)" }.joined(separator: "\n")
    let text = "Ini:\n```html\n<!doctype html><title>Jam</title><b>x</b>\n```\n```sh\nls\n```\n```swift\n\(long)\n```\n```svg\n<svg></svg>\n```"
    let found = Artifact.find(in: text, answer: 2)
    #expect(found.map(\.title) == ["Jam", "Kode swift", "Gambar SVG"])
    #expect(found.map(\.canPreview) == [true, false, true])
    #expect(found.map(\.id) == ["2-1", "2-3", "2-4"])
}

@Test func patchesAreReadPerFile() {
    let patch = "Index: /w/a.txt\n===\n--- /w/a.txt\n+++ /w/a.txt\n@@ -1,2 +1,3 @@\n satu\n-dua\n+tiga\n+--- bukan kepala\n"
    let change = FileChange.parse(patch)
    #expect(change.map(\.path) == ["/w/a.txt"])
    #expect(change.first?.added == 2 && change.first?.removed == 1)
    #expect(change.first?.lines.map(\.kind) == [.hunk, .same, .removed, .added, .added])
}

@Test @MainActor func changesComeFromFinishedEdits() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"tool_start","chat_id":"a","call_id":"c","name":"write","summary":"write x"}"#))
    s.apply(try event(#"{"type":"tool_end","chat_id":"a","call_id":"c","ok":true,"output":"o","patch":"--- /w/x\n+++ /w/x\n@@ -0,0 +1,1 @@\n+isi\n"}"#))
    #expect(s.changes.map(\.path) == ["/w/x"])
}

@Test @MainActor func aSubagentStepStaysOpenWhileTheAgentTalks() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"tool_start","chat_id":"a","call_id":"c","name":"subagent","summary":"subagent cari"}"#))
    s.apply(try event(#"{"type":"tool_progress","chat_id":"a","call_id":"c","line":"grep foo"}"#))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"Sebentar."}"#))
    #expect(traces(s)[0].finished == false)
    s.apply(try event(#"{"type":"tool_progress","chat_id":"a","call_id":"c","line":"read bar"}"#))
    #expect(traces(s)[0].steps[0].detail == "grep foo\nread bar")
    s.apply(try event(#"{"type":"tool_end","chat_id":"a","call_id":"c","ok":true,"output":"laporan"}"#))
    #expect(traces(s)[0].finished && traces(s)[0].steps[0].detail == "laporan")
}

@Test @MainActor func aFinishedPageOpensInThePanel() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"```html\n<title>Jam</title>\n```"}"#))
    #expect(s.panel == nil)
    s.apply(try event(#"{"type":"turn_done","chat_id":"a","reason":"done"}"#))
    #expect(s.panel == .artifacts && s.artifact?.title == "Jam")
}

@Test @MainActor func filesGoWithTheMessage() throws {
    let sent = Sent()
    let s = state(sent)
    s.apply(try event(#"{"type":"models","models":[{"name":"m","size_bytes":1,"supports_tools":true,"supports_thinking":false,"supports_vision":false,"num_ctx":1}]}"#))
    s.apply(try event(chatA))
    s.draftFiles = [Attachment(name: "a.txt", mime: "text/plain", data: Data("isi".utf8))]
    s.effort = .max
    s.send(text: "baca")
    #expect(sent.commands.last!.contains(#""data":"aXNp""#) && sent.commands.last!.contains(#""effort":"max""#))
    #expect(s.draftFiles.isEmpty)
    guard case .user(_, let files) = s.items[0].kind else { Issue.record("bukan pesan"); return }
    #expect(files.map(\.name) == ["a.txt"])
}

@Test @MainActor func imagesNeedAModelThatSees() throws {
    let sent = Sent()
    let s = state(sent)
    s.apply(try event(#"{"type":"models","models":[{"name":"m","size_bytes":1,"supports_tools":true,"supports_thinking":false,"supports_vision":false,"num_ctx":1}]}"#))
    s.apply(try event(chatA))
    s.draftFiles = [Attachment(name: "a.png", mime: "image/png", data: Data())]
    #expect(s.blindToImages)
    s.send(text: "apa ini?")
    #expect(!sent.commands.contains { $0.contains("\"send\"") } && s.draftFiles.count == 1)
}

@Test func documentsAndPicturesAreConverted() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let rtf = folder.appendingPathComponent("a.rtf")
    let text = NSAttributedString(string: "Surat penting")
    try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rtf)
    let docx = folder.appendingPathComponent("b.docx")
    try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: docx)
    for url in [rtf, docx] {
        let file = try Attachment.load(url)
        #expect(file.mime == "text/plain" && String(decoding: file.data!, as: UTF8.self).contains("Surat penting"))
    }

    let big = folder.appendingPathComponent("c.png")
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4000, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    try bitmap.representation(using: .png, properties: [:])!.write(to: big)
    let picture = try Attachment.load(big)
    #expect(picture.isImage && NSBitmapImageRep(data: picture.data!)?.pixelsWide == 1568)

    let binary = folder.appendingPathComponent("d.bin")
    try Data([0xFF, 0x00, 0xFE, 0x81]).write(to: binary)
    #expect(throws: (any Error).self) { try Attachment.load(binary) }
    // A scan without text would reach the model as an empty page.
    let pdf = folder.appendingPathComponent("e.pdf")
    let document = PDFDocument()
    document.insert(PDFPage(), at: 0)
    document.write(to: pdf)
    #expect(throws: (any Error).self) { try Attachment.load(pdf) }
}

@Test func mcpFormBecomesTheUsualJson() throws {
    func server(_ target: String, _ secrets: String) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(MCPServer.json(name: "x", target: target, secrets: secrets).utf8)) as! [String: Any]
        return (object["mcpServers"] as! [String: Any])["x"] as! [String: Any]
    }
    let local = try server(#"npx -y "@a/b c" /tmp"#, "KEY=a=b\n\n")
    #expect(local["command"] as? String == "npx" && local["args"] as? [String] == ["-y", "@a/b c", "/tmp"])
    #expect(local["env"] as? [String: String] == ["KEY": "a=b"])
    let remote = try server("https://x/mcp", "Authorization: Bearer t")
    #expect(remote["url"] as? String == "https://x/mcp" && remote["headers"] as? [String: String] == ["Authorization": "Bearer t"])
}

@Test @MainActor func mcpStatusIsKept() throws {
    let s = state()
    s.apply(try event(#"{"type":"mcp","servers":[{"name":"x","target":"npx","enabled":true,"status":"failed","error":"tidak ada"}]}"#))
    #expect(s.mcp.first?.error == "tidak ada")
}

@Test func codeIsColouredByKind() {
    let code = "let a = \"if\" // let\nreturn 42"
    let found = Highlight.tokens(in: code).map { "\($0.kind):\(code[$0.range])" }
    #expect(found == ["keyword:let", "string:\"if\"", "comment:// let", "keyword:return", "number:42"])
}
