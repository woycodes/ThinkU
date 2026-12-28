import Foundation
import Observation

public struct ChatItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case user(String)
        case assistant(text: String, thinking: String)
        case tool(callId: String, summary: String, output: String?, ok: Bool)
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
        transmit(.send(chatId: chat.id, text: text, model: model))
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
        transmit(.retry(chatId: chat.id, model: model))
    }

    public func stop() {
        if let id = currentChat?.id { transmit(.stop(chatId: id)) }
    }

    public func reply(allow: Bool) {
        guard let permission = pendingPermission else { return }
        // A double-click on the previous card must not approve one nobody has read.
        if allow && now().timeIntervalSince(cardShown) < 0.5 { return }
        permissions[permission.chatId] = nil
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
                transmit(list.first.map { .openChat(chatId: $0.id) } ?? .newChat)
            }
        case .chat(let chat):
            if currentChat?.id != chat.id {
                errorBanner = nil
                if let model = chat.model, models.contains(where: { $0.name == model }) { selectedModel = model }
            }
            currentChat = chat
            items = Self.items(from: chat.messages, running: running.contains(chat.id))
            if running.contains(chat.id) { stale.insert(chat.id) }
        case .skills(let list):
            skills = list
        case .delta(let id, let kind, let delta):
            guard id == currentChat?.id else { return }
            if case .assistant = items.last?.kind {} else {
                items.append(ChatItem(kind: .assistant(text: "", thinking: "")))
            }
            if case .assistant(var text, var thinking) = items[items.count - 1].kind {
                if kind == .text { text += delta } else { thinking += delta }
                items[items.count - 1].kind = .assistant(text: text, thinking: thinking)
            }
        case .toolStart(let id, let callId, let summary):
            guard id == currentChat?.id else { return }
            items.append(ChatItem(kind: .tool(callId: callId, summary: summary, output: nil, ok: true)))
        case .permissionRequest(let permission):
            permissions[permission.chatId] = permission
            cardShown = now()
        case .toolEnd(let id, let callId, let ok, let output):
            permissions[id] = nil
            guard id == currentChat?.id else { return }
            let exact = items.firstIndex { if case .tool(callId, _, _, _) = $0.kind { true } else { false } }
            let index = exact ?? items.firstIndex { if case .tool(_, _, nil, _) = $0.kind { true } else { false } }
            if let index, case .tool(_, let summary, _, _) = items[index].kind {
                items[index].kind = .tool(callId: callId, summary: summary, output: output, ok: ok)
            }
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
    }

    private static func items(from messages: [Message], running: Bool) -> [ChatItem] {
        var items: [ChatItem] = []
        var calls: [ToolCall] = []
        func label(_ call: ToolCall) -> String {
            [call.function.name, call.function.target].compactMap { $0 }.joined(separator: " ")
        }
        func flush(output: String?) {
            for call in calls {
                items.append(ChatItem(kind: .tool(callId: "", summary: label(call), output: output, ok: true)))
            }
            calls = []
        }
        for message in messages {
            switch message.role {
            case "user":
                flush(output: "")
                items.append(ChatItem(kind: .user(message.content)))
            case "assistant":
                flush(output: "")
                let thinking = message.thinking ?? ""
                if !message.content.isEmpty || !thinking.isEmpty {
                    items.append(ChatItem(kind: .assistant(text: message.content, thinking: thinking)))
                }
                calls = message.toolCalls ?? []
            case "tool":
                let summary = calls.isEmpty ? message.toolName ?? "tool" : label(calls.removeFirst())
                items.append(ChatItem(kind: .tool(callId: "", summary: summary, output: message.content, ok: true)))
            default:
                break
            }
        }
        flush(output: running ? nil : "")
        return items
    }
}
