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
        case user(String)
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

public struct PullProgress: Equatable, Sendable {
    public let name: String
    public let status: String
    public let completed, total: Int64
}

@Observable @MainActor
public final class AppState {
    public private(set) var chats: [ChatSummary] = []
    public private(set) var currentChat: Chat?
    public private(set) var items: [ChatItem] = []
    public private(set) var models: [ModelInfo] = []
    public private(set) var skills: [SkillInfo] = []
    public private(set) var pull: PullProgress?
    public var selectedModel: String?
    public private(set) var server: ServerInfo?
    public private(set) var loaded: [LoadedModel] = []
    public private(set) var lastStats: Stats?
    public private(set) var totalTokens = (input: 0, output: 0)
    public var think = true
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

    public func command(_ command: CoreCommand) { transmit(command) }

    public func start() {
        transmit(.listModels)
        transmit(.listSkills)
        transmit(.listChats)
        transmit(.getServer)
    }

    public func coreRestarted() {
        running = []
        permissions = [:]
        stale = []
        pull = nil
        start()
        if let id = currentChat?.id { transmit(.openChat(chatId: id)) }
    }

    public func send(text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chat = currentChat, let model = selectedModel, !isRunning, !text.isEmpty else { return }
        errorBanner = nil
        items.append(ChatItem(kind: .user(text)))
        running.insert(chat.id)
        transmit(.send(chatId: chat.id, text: text, model: model, think: think))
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
        transmit(.retry(chatId: chat.id, model: model, think: think))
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
            pull = nil
            if errorBanner?.code == "ollama_down" { errorBanner = nil }
            if !list.contains(where: { $0.name == selectedModel }) { selectedModel = list.first?.name }
        case .pullProgress(let name, let status, let completed, let total):
            pull = PullProgress(name: name, status: status, completed: completed, total: total)
        case .chats(let list):
            let had = currentChat.map { current in chats.contains { $0.id == current.id } } ?? false
            chats = list
            let gone = had && !list.contains { $0.id == currentChat?.id }
            if gone || currentChat == nil {
                currentChat = nil
                items = []
                lastStats = nil
                totalTokens = (0, 0)
                transmit(list.first.map { .openChat(chatId: $0.id) } ?? .newChat)
            }
        case .chat(let chat):
            if currentChat?.id != chat.id {
                errorBanner = nil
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
                updateTrace { trace in trace.steps[trace.steps.count - 1].detail += delta }
            } else {
                closeSteps()
                if case .answer(let text, let stats) = items.last?.kind {
                    items[items.count - 1].kind = .answer(text: text + delta, stats: stats)
                } else {
                    items.append(ChatItem(kind: .answer(text: delta, stats: nil)))
                }
            }
        case .toolStart(let id, let callId, let summary):
            guard id == currentChat?.id else { return }
            // Several calls of one reply run one after another, so earlier steps are over.
            closeSteps()
            var step = Step(kind: .tool, label: summary)
            step.callId = callId
            begin(step)
        case .permissionRequest(let permission):
            permissions[permission.chatId] = permission
            cardShown = now()
            if permission.chatId == currentChat?.id { begin(Step(kind: .permission, label: "Menunggu izin"), closingOthers: false) }
        case .toolEnd(let id, let callId, let ok, let output):
            permissions[id] = nil
            guard id == currentChat?.id else { return }
            updateTrace { trace in
                end(&trace) { $0.kind == .permission }
                let index = trace.steps.firstIndex { $0.kind == .tool && $0.callId == callId }
                    ?? trace.steps.firstIndex { $0.kind == .tool && $0.seconds == nil }
                guard let index else { return }
                trace.steps[index].detail = output
                trace.steps[index].ok = ok
                if trace.steps[index].seconds == nil {
                    trace.steps[index].seconds = now().timeIntervalSince(trace.steps[index].started)
                }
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
            if reason == "step_limit", id == currentChat?.id {
                errorBanner = Banner(chatId: id, code: "step_limit", message: "Batas 25 langkah tercapai. Kirim pesan untuk melanjutkan.")
            }
            if stale.remove(id) != nil, id == currentChat?.id { transmit(.openChat(chatId: id)) }
        case .error(let id, let code, let message):
            // "busy" and "warning" are notices; the turn goes on.
            if let id, code != "busy", code != "warning" { finish(id) }
            pull = nil
            if id == nil || id == currentChat?.id {
                errorBanner = Banner(chatId: id, code: code, message: message)
            }
        }
    }

    private func finish(_ id: String) {
        running.remove(id)
        permissions[id] = nil
        if id == currentChat?.id { closeSteps() }
    }

    private var openStep: Step? {
        guard case .trace(let trace) = items.last?.kind else { return nil }
        return trace.steps.last { $0.seconds == nil }
    }

    /// Changes the trace at the end of the conversation, if it ends with one.
    private func updateTrace(_ change: (inout Trace) -> Void) {
        guard case .trace(var trace) = items.last?.kind else { return }
        change(&trace)
        items[items.count - 1].kind = .trace(trace)
    }

    private func end(_ trace: inout Trace, where matches: (Step) -> Bool) {
        for i in trace.steps.indices where trace.steps[i].seconds == nil && matches(trace.steps[i]) {
            trace.steps[i].seconds = now().timeIntervalSince(trace.steps[i].started)
        }
    }

    private func closeSteps() {
        updateTrace { trace in end(&trace) { _ in true } }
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
                items.append(ChatItem(kind: .user(message.content)))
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
                    trace.steps.append(Step(kind: .tool, label: label, started: now()))
                }
            case "tool":
                if open.isEmpty { break }
                let i = open.removeFirst()
                trace.steps[i].detail = message.content
                trace.steps[i].seconds = 0
            default:
                break
            }
        }
        flush()
        return items
    }
}
