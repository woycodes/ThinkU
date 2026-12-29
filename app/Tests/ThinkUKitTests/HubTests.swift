import Foundation
import Testing
@testable import ThinkUKit

private let gb: Int64 = 1_000_000_000

private func page(_ request: Int, _ ids: [String], next: String? = nil) throws -> CoreEvent {
    let models = ids.map { #"{"id":"\#($0)","downloads":1,"likes":2,"params":3,"context_length":4,"tools":true,"vision":false,"gated":false,"updated":"2026-12-01"}"# }
    return try event(#"{"type":"hub","request":\#(request),"models":[\#(models.joined(separator: ","))],"next":\#(next.map { "\"\($0)\"" } ?? "null"),"error":null}"#)
}

@Test @MainActor func searchingKeepsOnlyTheNewestAnswerAndAddsPages() throws {
    let sent = Sent()
    let s = state(sent)
    s.hubSearch.query = "a"
    s.searchHub()
    s.hubSearch.query = "ab"
    s.searchHub()
    #expect(s.isSearchingHub && sent.commands.count == 2)
    s.apply(try page(1, ["lama/x"]))
    #expect(s.hubModels.isEmpty && s.isSearchingHub)
    s.apply(try page(2, ["u/x", "u/y"], next: "n"))
    #expect(s.hubModels.map(\.id) == ["u/x", "u/y"] && !s.isSearchingHub)
    s.moreFromHub()
    s.moreFromHub()
    #expect(sent.commands.count == 3 && sent.commands[2].contains(#""next":"n""#))
    s.apply(try page(3, ["u/y", "u/z"]))
    #expect(s.hubModels.map(\.id) == ["u/x", "u/y", "u/z"])
    s.moreFromHub()
    #expect(sent.commands.count == 3)
}

@Test @MainActor func reopeningTheBrowserDoesNotSearchAgain() throws {
    let sent = Sent()
    let s = state(sent)
    s.searchHubIfNeeded()
    s.apply(try page(1, ["u/x"]))
    s.searchHubIfNeeded()
    #expect(sent.commands.count == 1)
    s.hubSearch.vision = true
    s.searchHubIfNeeded()
    #expect(sent.commands.count == 2 && sent.commands[1].contains(#""vision":true"#))
    s.apply(try event(#"{"type":"hub","request":2,"models":[],"next":null,"error":"putus"}"#))
    #expect(s.hubError == "putus" && s.hubModels.isEmpty)
    s.searchHubIfNeeded()
    #expect(sent.commands.count == 3 && s.hubError == nil)
}

@Test @MainActor func sizesAreAskedOnceUnlessItFailed() throws {
    let sent = Sent()
    let s = state(sent)
    s.loadHubFiles("u/x")
    s.loadHubFiles("u/x")
    #expect(sent.commands.count == 1 && s.hubDetails["u/x"] == .loading)
    s.apply(try event(#"{"type":"hub_files","id":"u/x","files":[],"error":"terpecah"}"#))
    #expect(s.hubDetails["u/x"] == .failed("terpecah"))
    s.loadHubFiles("u/x")
    s.apply(try event(#"{"type":"hub_files","id":"u/x","files":[{"tag":"Q4_K_M","size_bytes":5}],"error":null}"#))
    #expect(s.hubDetails["u/x"] == .files([HubFile(tag: "Q4_K_M", sizeBytes: 5)]) && sent.commands.count == 2)
}

@Test @MainActor func downloadsGoOnSideBySideAndSurviveOtherEvents() throws {
    let sent = Sent()
    let s = state(sent)
    s.download("a", size: 10)
    s.download("a", size: 10)
    s.download("b")
    #expect(sent.commands.count == 2 && s.pulls.map(\.name) == ["a", "b"])
    s.apply(try event(#"{"type":"pull_progress","name":"a","status":"x","completed":5,"total":10}"#))
    s.apply(try event(#"{"type":"models","models":[]}"#))
    s.apply(try event(#"{"type":"error","code":"other","message":"lain"}"#))
    #expect(s.pulls.first?.fraction == 0.5 && s.pulls.count == 2)
    s.apply(try event(#"{"type":"pull_done","name":"a","outcome":"done","message":""}"#))
    s.apply(try event(#"{"type":"pull_done","name":"b","outcome":"failed","message":"disk penuh"}"#))
    #expect(s.pulls.map(\.failure) == ["disk penuh"])
    s.download("b")
    #expect(s.pulls.map(\.failure) == [nil] && sent.commands.count == 3)
    s.cancelDownload("b")
    #expect(sent.commands.last!.contains("cancel_pull"))
    s.apply(try event(#"{"type":"pull_done","name":"b","outcome":"stopped","message":""}"#))
    #expect(s.pulls.isEmpty)
}

@Test @MainActor func aCoreThatDiedLeavesItsDownloadsResumable() throws {
    let s = state()
    s.download("a")
    s.coreRestarted()
    #expect(s.pulls.first?.failure != nil)
    s.dismissDownload("a")
    #expect(s.pulls.isEmpty)
}

@Test @MainActor func installedModelsAreRecognised() throws {
    let s = state()
    s.apply(try event(#"{"type":"models","models":[{"name":"hf.co/U/X-GGUF:Q4_K_M","size_bytes":1,"supports_tools":true,"supports_thinking":false,"num_ctx":1}]}"#))
    #expect(s.isInstalled("hf.co/u/x-gguf:q4_k_m") && !s.isInstalled("hf.co/U/X-GGUF:Q8_0"))
    #expect(s.models[0].title == "X Q4_K_M")
    #expect(ModelName.short("qwen3:4b") == "qwen3:4b")
}

@Test func fitDependsOnTheMac() {
    let mac = 17_179_869_184 as Int64
    #expect(ModelFit.of(3 * gb, memory: mac) == .good)
    #expect(ModelFit.of(10 * gb, memory: mac) == .tight)
    #expect(ModelFit.of(20 * gb, memory: mac) == .tooBig)
    #expect(ModelFit.maxBillions(memory: mac) == 18)
}

@Test func theSuggestedSizeIsBalancedAndFits() {
    let mac = 17_179_869_184 as Int64
    let files = [("Q2_K", 2), ("Q4_K_M", 5), ("Q8_0", 8)].map { HubFile(tag: $0.0, sizeBytes: Int64($0.1) * gb) }
    #expect(ModelFit.suggestion(in: files, memory: mac)?.tag == "Q4_K_M")
    #expect(ModelFit.suggestion(in: files.map { HubFile(tag: $0.tag, sizeBytes: $0.sizeBytes * 2) }, memory: mac)?.tag == "Q2_K")
    #expect(ModelFit.suggestion(in: [HubFile(tag: "Q4_K_M", sizeBytes: 90 * gb)], memory: mac) == nil)
}

@Test func theListShowsTheSuggestedSizeAndTheRange() {
    let mac = 17_179_869_184 as Int64
    let files = [("Q2_K", 2), ("Q4_K_M", 5), ("Q8_0", 8)].map { HubFile(tag: $0.0, sizeBytes: Int64($0.1) * gb) }
    #expect(HubDetail.files(files).preview(memory: mac) == HubPreview(size: 5 * gb, range: 2 * gb...8 * gb))
    // Nothing runs well, so the smallest is the best there is.
    let big = [HubFile(tag: "Q8_0", sizeBytes: 90 * gb), HubFile(tag: "Q4_0", sizeBytes: 50 * gb)]
    #expect(HubDetail.files(big).preview(memory: mac)?.size == 50 * gb)
    #expect(HubDetail.files([files[1]]).preview(memory: mac) == HubPreview(size: 5 * gb, range: nil))
    #expect(HubDetail.loading.preview(memory: mac) == nil && HubDetail.files([]).preview(memory: mac) == nil)
}

@Test func qualityIsExplainedFromTheTag() {
    func quality(_ tag: String) -> String { HubFile(tag: tag, sizeBytes: 1).quality }
    #expect(quality("UD-IQ2_M") == "Kualitas jauh menurun")
    #expect(quality("Q4_K_M") == "Seimbang")
    #expect(quality("Q8_0") == "Hampir sama dengan asli")
    #expect(quality("BF16") == "Asli, tanpa kompresi")
    #expect(quality("latest") == "")
}

// Ollama skips a small file it already has, so the bytes never reach the listed total.
@Test @MainActor func checkingTheFileIsSaidEvenWhenTheBytesStopShort() throws {
    let s = state()
    s.download("a", size: 21_388_698_551)
    s.apply(try event(#"{"type":"pull_progress","name":"a","status":"pulling b6a6","completed":21388697990,"total":21388698551}"#))
    #expect(s.pulls[0].stage == nil)
    s.apply(try event(#"{"type":"pull_progress","name":"a","status":"verifying sha256 digest","completed":21388697990,"total":21388698551}"#))
    #expect(s.pulls[0].stage == .checking)
    s.apply(try event(#"{"type":"pull_progress","name":"a","status":"writing manifest","completed":21388697990,"total":21388698551}"#))
    #expect(s.pulls[0].stage == .finishing)
}

@Test @MainActor func movingTheModelsShowsProgressUntilItEnds() throws {
    let sent = Sent()
    let s = state(sent)
    s.moveModels(to: "/Volumes/X/model")
    s.moveModels(to: "/lain")
    #expect(sent.commands.count == 1 && sent.commands[0].contains("move_models") && s.move != nil)
    s.apply(try event(#"{"type":"move_progress","completed":5,"total":10}"#))
    #expect(s.move?.fraction == 0.5)
    s.cancelMove()
    #expect(sent.commands.last!.contains("cancel_move"))
    s.apply(try event(#"{"type":"move_done","outcome":"stopped","message":""}"#))
    #expect(s.move == nil && s.moveFailure == nil)
    s.moveModels(to: "/a")
    s.apply(try event(#"{"type":"move_done","outcome":"failed","message":"disk penuh"}"#))
    #expect(s.move == nil && s.moveFailure == "disk penuh")
    s.moveModels(to: "/b")
    s.coreRestarted()
    #expect(s.move == nil && s.moveFailure != nil)
}
