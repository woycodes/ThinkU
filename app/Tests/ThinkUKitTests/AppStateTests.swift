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
        #"{"type":"pull_done","name":"m","outcome":"done","message":""}"#,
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
    let data = CoreCommand.send(chatId: "a", text: "hi", model: "m", think: false, effort: .extra, files: []).json()
    let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    #expect(object["chat_id"] as? String == "a" && object["think"] as? Bool == false && object["effort"] as? String == "extra")
}

@Test @MainActor func deltasAppendToLastAssistantItem() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"thinking","text":"pikir"}"#))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"Ha"}"#))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"lo"}"#))
    #expect(s.items.count == 2)
    #expect(steps(s) == ["thinking:pikir"])
    #expect(answers(s) == ["Halo"])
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
    s.apply(try event(#"{"type":"chat","chat":{"id":"a","title":"T","updated_at":1,"messages":[{"role":"user","content":"u"},{"role":"assistant","content":"","thinking":"hm","thinking_ms":2500,"tool_calls":[{"function":{"name":"read_file","arguments":{"path":"x.rs"}}}]},{"role":"tool","content":"isi","tool_name":"read_file"},{"role":"assistant","content":"beres","stats":{"prompt_tokens":10,"output_tokens":4,"load_ms":0,"prompt_ms":1,"eval_ms":2000,"total_ms":3000,"num_ctx":4096}}]}}"#))
    #expect(s.items.count == 3)
    #expect(steps(s) == ["thinking:hm", "tool:isi"])
    #expect(answers(s) == ["beres"])
    #expect(s.lastStats?.outputTokens == 4 && s.lastStats?.tokensPerSecond == 2)
    #expect(s.totalTokens.input == 10 && s.totalTokens.output == 4)
}

@Test @MainActor func sendAppendsUserItemAndBlocksWhileRunning() throws {
    let sent = Sent()
    let s = state(sent)
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"models","models":[{"name":"m","size_bytes":1,"supports_tools":true,"supports_thinking":false,"num_ctx":1}]}"#))
    s.send(text: "  halo  ")
    s.send(text: "dua")
    #expect(s.items.map(\.kind) == [.user(text: "halo", files: [])] && s.isRunning)
    #expect(sent.commands.filter { $0.contains("\"send\"") }.count == 1)
    #expect(sent.commands.last!.contains("\"think\":true"))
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

@MainActor func traces(_ s: AppState) -> [Trace] {
    s.items.compactMap { if case .trace(let t) = $0.kind { t } else { nil } }
}

@MainActor func steps(_ s: AppState) -> [String] {
    traces(s).flatMap(\.steps).map { "\($0.kind):\($0.detail)" }
}

@MainActor func answers(_ s: AppState) -> [String] {
    s.items.compactMap { if case .answer(let text, _) = $0.kind { text } else { nil } }
}

@Test @MainActor func turnIsTimedStepByStep() throws {
    let s = state()
    var time = Date(timeIntervalSince1970: 100)
    s.now = { time }
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"phase","chat_id":"a","phase":"loading_model"}"#))
    time += 2
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"thinking","text":"x"}"#))
    time += 3
    s.apply(try event(#"{"type":"tool_start","chat_id":"a","call_id":"c","name":"run_command","summary":"Jalankan ls"}"#))
    s.apply(try event(#"{"type":"permission_request","chat_id":"a","request_id":"r","name":"run_command","detail":"ls"}"#))
    time += 4
    s.reply(allow: true)
    time += 1
    s.apply(try event(#"{"type":"tool_end","chat_id":"a","call_id":"c","ok":false,"output":"gagal"}"#))
    s.apply(try event(#"{"type":"turn_done","chat_id":"a","reason":"done"}"#))
    let trace = try #require(traces(s).first)
    #expect(trace.steps.map(\.kind) == [.loading, .thinking, .tool, .permission])
    #expect(trace.steps.map(\.seconds) == [2, 3, 5, 4])
    #expect(trace.steps[2].ok == false && trace.finished && trace.seconds == 10 && trace.toolCount == 1)
}

@Test @MainActor func statsSitUnderTheAnswer() throws {
    let s = state()
    s.apply(try event(chatA))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"hai"}"#))
    s.apply(try event(#"{"type":"stats","chat_id":"a","stats":{"prompt_tokens":7,"output_tokens":3,"load_ms":0,"prompt_ms":0,"eval_ms":0,"total_ms":900,"num_ctx":100}}"#))
    guard case .answer(_, let stats) = s.items.last?.kind else { Issue.record("no answer"); return }
    #expect(stats?.promptTokens == 7 && stats?.tokensPerSecond == nil && s.lastStats?.contextUsed == 0.1)
}

@Test @MainActor func serverAndMemoryEventsAreKept() throws {
    let s = state()
    s.apply(try event(#"{"type":"server","status":"running","version":"1","log":"l","settings":{"port":11434,"expose":false,"models_dir":"/m","context_length":32768,"keep_alive":"5m","num_parallel":1,"max_loaded":1,"flash_attention":true,"kv_cache_type":"f16","auto_start":true}}"#))
    s.apply(try event(#"{"type":"memory","models":[{"name":"m","size":10,"size_vram":8,"context_length":4096}]}"#))
    #expect(s.server?.status == "running" && s.server?.settings.modelsDir == "/m" && s.loaded.first?.sizeVram == 8)
    let data = CoreCommand.setServer(s.server!.settings).json()
    #expect(String(data: data, encoding: .utf8)!.contains("\"num_parallel\":1"))
}

@Test @MainActor func statsOfAToolOnlyReplyLeaveTheEarlierAnswerAlone() throws {
    let s = state()
    s.apply(try event(chatA))
    func stats(_ output: Int) throws -> CoreEvent {
        try event(#"{"type":"stats","chat_id":"a","stats":{"prompt_tokens":1,"output_tokens":\#(output),"load_ms":0,"prompt_ms":1,"eval_ms":1,"total_ms":2,"num_ctx":100}}"#)
    }
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"text","text":"Halo"}"#))
    s.apply(try stats(5))
    s.apply(try event(#"{"type":"delta","chat_id":"a","kind":"thinking","text":"x"}"#))
    s.apply(try stats(99))
    let footers = s.items.compactMap { if case .answer(_, let stats) = $0.kind { stats?.outputTokens } else { nil } }
    #expect(footers == [5])
}

@Test @MainActor func reloadOpensOnlyTheChatOnScreen() throws {
    let sent = Sent()
    let s = state(sent)
    s.apply(try event(chatA))
    sent.commands = []
    s.apply(try event(#"{"type":"reload","chat_id":"b"}"#))
    #expect(sent.commands.isEmpty)
    s.apply(try event(#"{"type":"reload","chat_id":"a"}"#))
    #expect(sent.commands.count == 1 && sent.commands[0].contains("open_chat"))
}

@Test func toolCallLabelsNameTheirTarget() throws {
    func target(_ arguments: String) throws -> String? {
        let json = #"{"name":"t","arguments":\#(arguments)}"#
        return try JSONDecoder().decode(ToolCall.Function.self, from: Data(json.utf8)).target
    }
    #expect(try target(#"{"url":"https://x"}"#) == "https://x")
    #expect(try target(#"{"id":"rapi"}"#) == "rapi")
}
