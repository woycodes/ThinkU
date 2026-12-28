import Foundation
import Testing
@testable import ThinkUKit

@MainActor final class Sent { var commands: [String] = [] }

@MainActor func state(_ sent: Sent = Sent()) -> AppState {
    AppState { sent.commands.append(String(data: $0.json(), encoding: .utf8)!) }
}

func event(_ json: String) throws -> CoreEvent {
    try CoreEvent.decode(Data(json.utf8))
}

let chatA = #"{"type":"chat","chat":{"id":"a","title":"T","updated_at":1,"workdir":null,"model":"m","messages":[]}}"#

@Test func decodesEveryEventSample() throws {
    let samples = [
        #"{"type":"models","models":[{"name":"m","size_bytes":1,"supports_tools":true,"supports_thinking":false,"num_ctx":32768}]}"#,
        #"{"type":"pull_progress","name":"m","status":"x","completed":1,"total":2}"#,
        #"{"type":"chats","chats":[{"id":"a","title":"T","updated_at":1}]}"#,
        chatA,
        #"{"type":"skills","skills":[{"name":"s","description":"d","enabled":true}]}"#,
        #"{"type":"delta","chat_id":"a","kind":"thinking","text":"x"}"#,
        #"{"type":"tool_start","chat_id":"a","call_id":"c","name":"read_file","summary":"s"}"#,
        #"{"type":"permission_request","chat_id":"a","request_id":"r","name":"run_command","detail":"ls"}"#,
        #"{"type":"tool_end","chat_id":"a","call_id":"c","ok":true,"output":"o"}"#,
        #"{"type":"turn_done","chat_id":"a","reason":"done"}"#,
        #"{"type":"error","code":"other","message":"m"}"#,
    ]
    for s in samples { _ = try event(s) }
}

@Test @MainActor func encodesSendWithSnakeCase() throws {
    let data = CoreCommand.send(chatId: "a", text: "hi", model: "m").json()
    let object = try JSONSerialization.jsonObject(with: data) as! [String: String]
    #expect(object == ["type": "send", "chat_id": "a", "text": "hi", "model": "m"])
}

@Test @MainActor func deltasAppendToLastAssistantItem() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"thinking","text":"pikir"}"#))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"Ha"}"#))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"lo"}"#))
    #expect(s.items.map(\.kind) == [.assistant(text: "Halo", thinking: "pikir")])
}

@Test @MainActor func deltaForOtherChatIgnored() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"delta","chat_id":"b","kind":"text","text":"x"}"#))
    #expect(s.items.isEmpty)
}

@Test @MainActor func permissionRequestSetsPendingAndTurnDoneClearsIt() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"permission_request","chat_id":"a","request_id":"r","name":"run_command","detail":"ls"}"#))
    #expect(s.pendingPermission?.requestId == "r")
    s.apply(try event(chatA.replacingOccurrences(of: #""id":"a""#, with: #""id":"b""#)))
    #expect(s.pendingPermission == nil)
    s.apply(try event(chatA))
    #expect(s.pendingPermission?.requestId == "r")
    s.apply(try event(#"{"type":"turn_done","chat_id":"a","reason":"stopped"}"#))
    #expect(s.pendingPermission == nil && !s.isRunning)
}

@Test @MainActor func openChatRebuildsItemsFromMessages() throws {
    let s = state()
    s.apply(try event(#"{"type":"chat","chat":{"id":"a","title":"T","updated_at":1,"messages":[{"role":"user","content":"u"},{"role":"assistant","content":"","tool_calls":[{"function":{"name":"read_file","arguments":{"path":"x.rs"}}}]},{"role":"tool","content":"isi","tool_name":"read_file"},{"role":"assistant","content":"beres"}]}}"#))
    #expect(s.items.map(\.kind) == [
        .user("u"),
        .tool(callId: "", summary: "read_file x.rs", output: "isi", ok: true),
        .assistant(text: "beres", thinking: ""),
    ])
}

@Test @MainActor func sendAppendsUserItemAndBlocksWhileRunning() throws {
    let sent = Sent()
    let s = state(sent)
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"models","models":[{"name":"m","size_bytes":1,"supports_tools":true,"supports_thinking":false,"num_ctx":1}]}"#))
    s.send(text: "  halo  ")
    s.send(text: "dua")
    #expect(s.items.map(\.kind) == [.user("halo")] && s.isRunning)
    #expect(sent.commands.filter { $0.contains("\"send\"") }.count == 1)
}

@Test @MainActor func busyErrorKeepsTurnAndPermission() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"permission_request","chat_id":"a","request_id":"r","name":"run_command","detail":"ls"}"#))
    for code in ["busy", "warning"] {
        s.apply(try event(#"{"type":"error","chat_id":"a","code":"\#(code)","message":"m"}"#))
        #expect(s.pendingPermission?.requestId == "r")
    }
}

@Test @MainActor func retryOnlyRerunsTheChatThatFailed() throws {
    let sent = Sent()
    let s = state(sent)
    s.apply(try event(chatA.replacingOccurrences(of: #""messages":[]"#, with: #""messages":[{"role":"user","content":"u"}]"#)))
    s.apply(try event(#"{"type":"models","models":[{"name":"m","size_bytes":1,"supports_tools":true,"supports_thinking":false,"num_ctx":1}]}"#))
    s.apply(try event(#"{"type":"error","code":"ollama_down","message":"m"}"#))
    s.retry()
    #expect(!sent.commands.contains { $0.contains("\"retry\"") })
    s.apply(try event(#"{"type":"error","chat_id":"a","code":"ollama_down","message":"m"}"#))
    s.retry()
    #expect(sent.commands.contains { $0.contains("\"retry\"") })
}

@Test @MainActor func allowIgnoredRightAfterACardAppears() throws {
    let sent = Sent()
    var time = Date(timeIntervalSince1970: 100)
    let s = state(sent)
    s.now = { time }
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"permission_request","chat_id":"a","request_id":"r","name":"run_command","detail":"ls"}"#))
    s.reply(allow: true)
    #expect(sent.commands.isEmpty && s.pendingPermission != nil)
    time += 1
    s.reply(allow: true)
    #expect(sent.commands.count == 1 && s.pendingPermission == nil)
}
