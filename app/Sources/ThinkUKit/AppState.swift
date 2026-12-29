import Foundation
import Observation

public struct Step: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case loading, prompt, thinking, tool, permission }
    public let id = UUID()
    public let kind: Kind
    public var label: String
    public var detail = ""
    /// `nil` while running.
    public var seconds: Double?
    public var started = Date.distantPast
    public var ok = true
    public var callId = ""
    /// Goes on while the agent does other things, like a subagent.
    public var background = false
    /// What an edit changed.
    public var patch: String?
}

/// The work done between two pieces of answer text.
public struct Trace: Equatable, Sendable {
    public var steps: [Step] = []
    public var finished: Bool { steps.allSatisfy { $0.seconds != nil } }
    /// Waiting for permission happens inside a tool step, so it is not added again.
    public var seconds: Double { steps.filter { $0.kind != .permission }.compactMap(\.seconds).reduce(0, +) }
    public var toolCount: Int { steps.count { $0.kind == .tool } }
}

public struct ChatItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case user(text: String, files: [Attachment])
        case trace(Trace)
        case answer(text: String, stats: Stats?)
    }
    public let id = UUID()
    public var kind: Kind
}

public struct Banner: Equatable, Sendable {
    public let chatId: String?
    public let code: String
    public let message: String

    public init(chatId: String?, code: String, message: String) {
        (self.chatId, self.code, self.message) = (chatId, code, message)
    }
}

public enum SettingsTab: String, CaseIterable, Sendable { case server, models, skills, mcp }

public enum PanelTab: String, CaseIterable, Sendable { case artifacts, changes, files }

@Observable @MainActor
public final class AppState {
    public private(set) var chats: [ChatSummary] = []
    public private(set) var currentChat: Chat?
    public private(set) var items: [ChatItem] = []
    public private(set) var models: [ModelInfo] = []
    public private(set) var skills: [SkillInfo] = []
    /// Downloads that run or failed, oldest first.
    public private(set) var pulls: [Pull] = []
    public private(set) var move: ModelMove?
    public private(set) var moveFailure: String?
    /// The page of the settings on screen; `nil` when closed.
    public var settings: SettingsTab?
    /// Whether the model page shows Hugging Face instead of what is installed.
    public var browsesHub = false
    public var hubSearch = HubSearch()
    public private(set) var hubModels: [HubModel] = []
    public private(set) var hubError: String?
    public private(set) var hubDetails: [String: HubDetail] = [:]
    public private(set) var isSearchingHub = false
    /// Counts searches, so that late answers to earlier ones can be told apart.
    private var hubRequest = 0
    private var hubNext: String?
    private var searched: HubSearch?
    public var selectedModel: String?
    public private(set) var server: ServerInfo?
    public private(set) var loaded: [LoadedModel] = []
    public private(set) var lastStats: Stats?
    public private(set) var totalTokens = (input: 0, output: 0)
    public var think = true
    public var effort = Effort.medium
    /// Whether the agent's thinking and steps are shown in the chat.
    public var showsProcess = true
    public var draftFiles: [Attachment] = []
    public private(set) var mcp: [MCPServer] = []
    /// What the panel beside the chat shows; `nil` hides it.
    public var panel: PanelTab?
    public var artifactId: String?
    var now: () -> Date = Date.init
    private var cardShown = Date.distantPast
    public var errorBanner: Banner?

    private var running: Set<String> = []
    private var permissions: [String: Permission] = [:]
    /// Chats rebuilt from disk mid-turn; reloaded when the turn ends.
    private var stale: Set<String> = []
    private let transmit: (CoreCommand) -> Void

    public init(transmit: @escaping (CoreCommand) -> Void) {
        self.transmit = transmit
    }

    public var pendingPermission: Permission? { currentChat.flatMap { permissions[$0.id] } }
    public var isRunning: Bool { currentChat.map { running.contains($0.id) } ?? false }
    public func isRunning(_ chatId: String) -> Bool { running.contains(chatId) }
    public var currentModel: ModelInfo? { models.first { $0.name == selectedModel } }

    /// Pictures are waiting to be sent to a model that cannot see them.
    public var blindToImages: Bool { draftFiles.contains(where: \.isImage) && currentModel?.supportsVision != true }

    public var artifacts: [Artifact] {
        let answers = items.compactMap { if case .answer(let text, _) = $0.kind { text } else { nil } }
        return answers.enumerated().flatMap { Artifact.find(in: $1, answer: $0) }
    }

    /// The one chosen, or else the newest.
    public var artifact: Artifact? {
        let all = artifacts
        return all.first { $0.id == artifactId } ?? all.last
    }

    /// Edits in this chat, newest first.
    public var changes: [FileChange] {
        let steps = items.flatMap { if case .trace(let trace) = $0.kind { trace.steps } else { [Step]() } }
        return steps.compactMap(\.patch).flatMap(FileChange.parse).reversed()
    }

    public func show(_ artifact: Artifact) {
        artifactId = artifact.id
        panel = .artifacts
    }

    /// Which answer of the chat an item is, for naming its artifacts.
    public func answerNumber(_ item: ChatItem) -> Int {
        items.prefix { $0.id != item.id }.count { if case .answer = $0.kind { true } else { false } }
    }

    public func attach(_ urls: [URL]) async {
        for url in urls {
            await attach { try Attachment.load(url) }
        }
    }

    public func attach(picture: Data) async {
        await attach { try Attachment.paste(picture) }
    }

    private func attach(_ load: @escaping @Sendable () throws -> Attachment) async {
        // Large PDFs take a while.
        switch await Task.detached(operation: { Result(catching: load) }).value {
        case .success(let file): draftFiles.append(file)
        case .failure(let error): errorBanner = Banner(chatId: nil, code: "attachment", message: error.localizedDescription)
        }
    }

    public func command(_ command: CoreCommand) { transmit(command) }

    public func start() {
        transmit(.listModels)
        transmit(.listSkills)
        transmit(.listMCP)
        transmit(.listChats)
        transmit(.getServer)
    }

    public func coreRestarted() {
        running = []
        permissions = [:]
        stale = []
        for i in pulls.indices where pulls[i].failure == nil { pulls[i].failure = "Unduhan terputus." }
        if move != nil { (move, moveFailure) = (nil, "Pemindahan terputus. Folder lama masih utuh.") }
        isSearchingHub = false
        searched = nil
        hubDetails = hubDetails.filter { $0.value != .loading }
        start()
        if let id = currentChat?.id { transmit(.openChat(chatId: id)) }
    }

    public func moveModels(to path: String) {
        guard move == nil else { return }
        (move, moveFailure) = (ModelMove(target: path), nil)
        transmit(.moveModels(path: path))
    }

    public func cancelMove() { transmit(.cancelMove) }

    public func dismissMoveFailure() { moveFailure = nil }

    public func searchHub() {
        hubModels = []
        hubNext = nil
        searched = hubSearch
        askHub()
    }

    /// Does nothing when the list already answers the current search.
    public func searchHubIfNeeded() {
        if searched != hubSearch || hubError != nil { searchHub() }
    }

    public func moreFromHub() {
        if hubNext != nil, !isSearchingHub { askHub() }
    }

    private func askHub() {
        hubRequest += 1
        isSearchingHub = true
        hubError = nil
        let most = hubSearch.fits ? ModelFit.maxBillions(memory: SystemMemory.read().total) : nil
        transmit(.searchHub(request: hubRequest, hubSearch, maxBillions: most, next: hubNext))
    }

    public func loadHubFiles(_ id: String) {
        switch hubDetails[id] {
        case .loading, .files: return
        case nil, .failed: break
        }
        hubDetails[id] = .loading
        transmit(.hubFiles(id: id))
    }

    public func isInstalled(_ name: String) -> Bool {
        models.contains { $0.name.lowercased() == name.lowercased() }
    }

    public func download(_ name: String, size: Int64 = 0) {
        if let i = pulls.firstIndex(where: { $0.name == name }) {
            if pulls[i].failure == nil { return }
            pulls[i].failure = nil
        } else {
            pulls.append(Pull(name: name, total: size))
        }
        transmit(.pullModel(name: name, size: size > 0 ? size : pulls.first { $0.name == name }?.total ?? 0))
    }

    public func cancelDownload(_ name: String) { transmit(.cancelPull(name: name)) }

    /// Clears a failed download from the list.
    public func dismissDownload(_ name: String) { pulls.removeAll { $0.name == name && $0.failure != nil } }

    public func send(text: String) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = typed.isEmpty && !draftFiles.isEmpty ? "Jelaskan lampiran ini." : typed
        guard let chat = currentChat, let model = selectedModel, !isRunning, !text.isEmpty, !blindToImages else { return }
        let files = draftFiles
        draftFiles = []
        errorBanner = nil
        items.append(ChatItem(kind: .user(text: text, files: files)))
        running.insert(chat.id)
        transmit(.send(chatId: chat.id, text: text, model: model, think: think, effort: effort, files: files))
    }

    public func retry() {
        let failed = errorBanner?.chatId
        errorBanner = nil
        // Only the chat whose turn failed is run again; other errors just reload.
        guard let chat = currentChat, chat.id == failed, let model = selectedModel, !isRunning, !items.isEmpty else {
            return start()
        }
        running.insert(chat.id)
        transmit(.listModels)
        transmit(.retry(chatId: chat.id, model: model, think: think, effort: effort))
    }

    public func stop() {
        if let id = currentChat?.id { transmit(.stop(chatId: id)) }
    }

    public func reply(allow: Bool) {
        guard let permission = pendingPermission else { return }
        // A double-click on the previous card must not approve one nobody has read.
        if allow && now().timeIntervalSince(cardShown) < 0.5 { return }
        permissions[permission.chatId] = nil
        updateTrace { trace in end(&trace) { $0.kind == .permission } }
        transmit(.permissionReply(requestId: permission.requestId, allow: allow))
    }

    public func apply(_ event: CoreEvent) {
        switch event {
        case .models(let list):
            models = list
            if errorBanner?.code == "ollama_down" { errorBanner = nil }
            if !list.contains(where: { $0.name == selectedModel }) { selectedModel = list.first?.name }
        case .pullProgress(let name, let status, let completed, let total):
            guard let i = pulls.firstIndex(where: { $0.name == name }) else { return }
            pulls[i].status = status
            pulls[i].completed = completed
            pulls[i].total = total
        case .pullDone(let name, let outcome, let message):
            if outcome == "failed", let i = pulls.firstIndex(where: { $0.name == name }) {
                pulls[i].failure = message
            } else {
                pulls.removeAll { $0.name == name }
            }
        case .moveProgress(let completed, let total):
            move?.completed = completed
            move?.total = total
        case .moveDone(let outcome, let message):
            move = nil
            if outcome == "failed" { moveFailure = message }
        case .hub(let request, let found, let next, let error):
            guard request == hubRequest else { return }
            isSearchingHub = false
            hubError = error
            if error == nil { hubNext = next }
            // Rankings move between two pages, so a model may come twice.
            hubModels += found.filter { new in !hubModels.contains { $0.id == new.id } }
        case .hubFiles(let id, let files, let error):
            hubDetails[id] = error.map { .failed($0) } ?? .files(files)
        case .chats(let list):
            let had = currentChat.map { current in chats.contains { $0.id == current.id } } ?? false
            chats = list
            let gone = had && !list.contains { $0.id == currentChat?.id }
            if gone || currentChat == nil {
                currentChat = nil
                items = []
                lastStats = nil
                totalTokens = (0, 0)
                transmit(list.first.map { .openChat(chatId: $0.id) } ?? .newChat(workdir: nil))
            }
        case .chat(let chat):
            if currentChat?.id != chat.id {
                errorBanner = nil
                artifactId = nil
                if let model = chat.model, models.contains(where: { $0.name == model }) { selectedModel = model }
            }
            currentChat = chat
            items = items(from: chat.messages, running: running.contains(chat.id))
            let used = chat.messages.compactMap(\.stats)
            lastStats = used.last
            totalTokens = (used.reduce(0) { $0 + $1.promptTokens }, used.reduce(0) { $0 + $1.outputTokens })
            if running.contains(chat.id) { stale.insert(chat.id) }
        case .skills(let list):
            skills = list
        case .phase(let id, let phase):
            guard id == currentChat?.id else { return }
            let loading = phase == "loading_model"
            begin(Step(kind: loading ? .loading : .prompt, label: loading ? "Memuat model" : "Memproses prompt"))
        case .delta(let id, let kind, let delta):
            guard id == currentChat?.id else { return }
            if kind == .thinking {
                if openStep?.kind != .thinking { begin(Step(kind: .thinking, label: "Berpikir")) }
                updateTrace { trace in
                    if let i = trace.steps.lastIndex(where: { $0.kind == .thinking }) { trace.steps[i].detail += delta }
                }
            } else {
                closeSteps()
                if case .answer(let text, let stats) = items.last?.kind {
                    items[items.count - 1].kind = .answer(text: text + delta, stats: stats)
                } else {
                    items.append(ChatItem(kind: .answer(text: delta, stats: nil)))
                }
            }
        case .toolStart(let id, let callId, let name, let summary):
            guard id == currentChat?.id else { return }
            // Several calls of one reply run one after another, so earlier steps are over.
            closeSteps()
            var step = Step(kind: .tool, label: summary)
            step.callId = callId
            step.background = name == "subagent"
            begin(step)
        case .permissionRequest(let permission):
            permissions[permission.chatId] = permission
            cardShown = now()
            if permission.chatId == currentChat?.id { begin(Step(kind: .permission, label: "Menunggu izin"), closingOthers: false) }
        case .toolProgress(let id, let callId, let line):
            guard id == currentChat?.id else { return }
            updateStep(callId) { $0.detail += ($0.detail.isEmpty ? "" : "\n") + line }
        case .mcp(let list):
            mcp = list
        case .toolEnd(let id, let callId, let ok, let output, let patch):
            permissions[id] = nil
            guard id == currentChat?.id else { return }
            updateTrace { trace in end(&trace) { $0.kind == .permission } }
            updateStep(callId) { step in
                step.detail = output
                step.ok = ok
                step.patch = patch
                if step.seconds == nil { step.seconds = now().timeIntervalSince(step.started) }
            }
        case .stats(let id, let stats):
            guard id == currentChat?.id else { return }
            lastStats = stats
            totalTokens = (totalTokens.input + stats.promptTokens, totalTokens.output + stats.outputTokens)
            // A reply with only tool calls has no answer of its own to sign.
            if case .answer(let text, _) = items.last?.kind {
                items[items.count - 1].kind = .answer(text: text, stats: stats)
            }
        case .reload(let id):
            if id == currentChat?.id { transmit(.openChat(chatId: id)) }
        case .server(let info):
            server = info
        case .memory(let models):
            loaded = models
        case .turnDone(let id, let reason):
            finish(id)
            if reason == "done", id == currentChat?.id, case .answer(let text, _) = items.last?.kind,
               let page = Artifact.find(in: text, answer: answerNumber(items[items.count - 1])).last(where: \.canPreview) {
                show(page)
            }
            if reason == "step_limit", id == currentChat?.id {
                errorBanner = Banner(chatId: id, code: "step_limit", message: "Batas langkah untuk effort \(effort.title) tercapai. Kirim pesan untuk melanjutkan, atau naikkan effort.")
            }
            if stale.remove(id) != nil, id == currentChat?.id { transmit(.openChat(chatId: id)) }
        case .error(let id, let code, let message):
            // "busy" and "warning" are notices; the turn goes on.
            if let id, code != "busy", code != "warning" { finish(id) }
            if id == nil || id == currentChat?.id {
                errorBanner = Banner(chatId: id, code: code, message: message)
            }
        }
    }

    private func finish(_ id: String) {
        running.remove(id)
        permissions[id] = nil
        guard id == currentChat?.id else { return }
        for i in items.indices {
            guard case .trace(var trace) = items[i].kind, !trace.finished else { continue }
            end(&trace) { _ in true }
            items[i].kind = .trace(trace)
        }
    }

    private var openStep: Step? {
        guard case .trace(let trace) = items.last?.kind else { return nil }
        return trace.steps.last { $0.seconds == nil && !$0.background }
    }

    /// Changes the trace at the end of the conversation, if it ends with one.
    private func updateTrace(_ change: (inout Trace) -> Void) {
        guard case .trace(var trace) = items.last?.kind else { return }
        change(&trace)
        items[items.count - 1].kind = .trace(trace)
    }

    /// Changes the step of a call, wherever it is by now; without a match, the running one.
    private func updateStep(_ callId: String, _ change: (inout Step) -> Void) {
        for matches in [{ (s: Step) in s.callId == callId }, { (s: Step) in s.seconds == nil }] {
            for i in items.indices.reversed() {
                guard case .trace(var trace) = items[i].kind,
                      let step = trace.steps.lastIndex(where: { $0.kind == .tool && matches($0) }) else { continue }
                change(&trace.steps[step])
                items[i].kind = .trace(trace)
                return
            }
        }
    }

    private func end(_ trace: inout Trace, where matches: (Step) -> Bool) {
        for i in trace.steps.indices where trace.steps[i].seconds == nil && matches(trace.steps[i]) {
            trace.steps[i].seconds = now().timeIntervalSince(trace.steps[i].started)
        }
    }

    private func closeSteps() {
        updateTrace { trace in end(&trace) { !$0.background } }
    }

    private func begin(_ step: Step, closingOthers: Bool = true) {
        var step = step
        step.started = now()
        if closingOthers { closeSteps() }
        if case .trace = items.last?.kind {} else { items.append(ChatItem(kind: .trace(Trace()))) }
        updateTrace { $0.steps.append(step) }
    }

    private func items(from messages: [Message], running: Bool) -> [ChatItem] {
        var items: [ChatItem] = []
        var trace = Trace()
        /// Index in `trace.steps` of calls whose result has not been seen.
        var open: [Int] = []
        func flush() {
            for i in open where !running { trace.steps[i].seconds = 0 }
            open = []
            if !trace.steps.isEmpty { items.append(ChatItem(kind: .trace(trace))) }
            trace = Trace()
        }
        for message in messages {
            switch message.role {
            case "user":
                flush()
                items.append(ChatItem(kind: .user(text: message.content, files: message.attachments ?? [])))
            case "assistant":
                if let thinking = message.thinking, !thinking.isEmpty {
                    var step = Step(kind: .thinking, label: "Berpikir", detail: thinking)
                    step.seconds = Double(message.thinkingMs ?? 0) / 1000
                    trace.steps.append(step)
                }
                if !message.content.isEmpty {
                    flush()
                    items.append(ChatItem(kind: .answer(text: message.content, stats: message.stats)))
                }
                for call in message.toolCalls ?? [] {
                    open.append(trace.steps.count)
                    let label = [call.function.name, call.function.target].compactMap { $0 }.joined(separator: " ")
                    var step = Step(kind: .tool, label: label, started: now())
                    step.background = call.function.name == "subagent"
                    trace.steps.append(step)
                }
            case "tool":
                if open.isEmpty { break }
                let i = open.removeFirst()
                trace.steps[i].detail = message.content
                trace.steps[i].patch = message.patch
                trace.steps[i].seconds = 0
            default:
                break
            }
        }
        flush()
        return items
    }
}
