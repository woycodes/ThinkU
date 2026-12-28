import Foundation

public enum CoreCommand: Sendable, Equatable {
    case listModels, listChats, newChat, listSkills
    case pullModel(name: String)
    case setNumCtx(model: String, numCtx: Int)
    case openChat(chatId: String), deleteChat(chatId: String), stop(chatId: String)
    case renameChat(chatId: String, title: String)
    case setWorkdir(chatId: String, path: String?)
    case send(chatId: String, text: String, model: String)
    case retry(chatId: String, model: String)
    case permissionReply(requestId: String, allow: Bool)
    case installSkill(path: String)
    case setSkillEnabled(name: String, enabled: Bool)
    case deleteSkill(name: String)

    public func json() -> Data {
        var object: [String: Any] = [:]
        func set(_ type: String, _ fields: [String: Any] = [:]) {
            object = fields
            object["type"] = type
        }
        switch self {
        case .listModels: set("list_models")
        case .listChats: set("list_chats")
        case .newChat: set("new_chat")
        case .listSkills: set("list_skills")
        case .pullModel(let name): set("pull_model", ["name": name])
        case .setNumCtx(let model, let numCtx): set("set_num_ctx", ["model": model, "num_ctx": numCtx])
        case .openChat(let id): set("open_chat", ["chat_id": id])
        case .deleteChat(let id): set("delete_chat", ["chat_id": id])
        case .stop(let id): set("stop", ["chat_id": id])
        case .renameChat(let id, let title): set("rename_chat", ["chat_id": id, "title": title])
        case .setWorkdir(let id, let path): set("set_workdir", ["chat_id": id, "path": path as Any? ?? NSNull()])
        case .send(let id, let text, let model): set("send", ["chat_id": id, "text": text, "model": model])
        case .retry(let id, let model): set("retry", ["chat_id": id, "model": model])
        case .permissionReply(let id, let allow): set("permission_reply", ["request_id": id, "allow": allow])
        case .installSkill(let path): set("install_skill", ["path": path])
        case .setSkillEnabled(let name, let enabled): set("set_skill_enabled", ["name": name, "enabled": enabled])
        case .deleteSkill(let name): set("delete_skill", ["name": name])
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}

public struct ModelInfo: Decodable, Sendable, Equatable, Identifiable {
    public let name: String
    public let sizeBytes: Int64
    public let supportsTools: Bool
    public let supportsThinking: Bool
    public let numCtx: Int
    public var id: String { name }
}

public struct ChatSummary: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let updatedAt: Int64
}

public struct SkillInfo: Decodable, Sendable, Equatable, Identifiable {
    public let name: String
    public let description: String
    public let enabled: Bool
    public var id: String { name }
}

public struct Chat: Decodable, Sendable {
    public let id: String
    public let title: String
    public var workdir: String?
    public let model: String?
    public let messages: [Message]
}

public struct Message: Decodable, Sendable {
    public let role: String
    public let content: String
    public let thinking: String?
    public let toolCalls: [ToolCall]?
    public let toolName: String?
}

public struct ToolCall: Decodable, Sendable {
    public struct Function: Decodable, Sendable {
        public let name: String
        /// The first telling argument, for the one-line label.
        public let target: String?
        enum Keys: String, CodingKey { case name, arguments }
        enum Argument: String, CodingKey { case path, command, pattern, name }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            name = try box.decode(String.self, forKey: .name)
            let args = try? box.nestedContainer(keyedBy: Argument.self, forKey: .arguments)
            target = [Argument.command, .pattern, .path, .name].lazy.compactMap { try? args?.decode(String.self, forKey: $0) }.first
        }
    }
    public let function: Function
}

public enum DeltaKind: String, Decodable, Sendable { case text, thinking }

public enum CoreEvent: Sendable {
    case models([ModelInfo])
    case pullProgress(name: String, status: String, completed: Int64, total: Int64)
    case chats([ChatSummary])
    case chat(Chat)
    case skills([SkillInfo])
    case delta(chatId: String, kind: DeltaKind, text: String)
    case toolStart(chatId: String, callId: String, summary: String)
    case permissionRequest(Permission)
    case toolEnd(chatId: String, callId: String, ok: Bool, output: String)
    case turnDone(chatId: String, reason: String)
    case error(chatId: String?, code: String, message: String)

    private struct Envelope: Decodable {
        let type: String
        let models: [ModelInfo]?, chats: [ChatSummary]?, chat: Chat?, skills: [SkillInfo]?
        let name, status, chatId, text, callId, summary, requestId, detail, output, reason, code, message: String?
        let kind: DeltaKind?
        let completed, total: Int64?
        let ok: Bool?
    }

    public static func decode(_ data: Data) throws -> CoreEvent {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let e = try decoder.decode(Envelope.self, from: data)
        func need<T>(_ value: T?) throws -> T {
            guard let value else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "kolom hilang: \(e.type)")) }
            return value
        }
        switch e.type {
        case "models": return .models(try need(e.models))
        case "pull_progress": return .pullProgress(name: try need(e.name), status: try need(e.status), completed: try need(e.completed), total: try need(e.total))
        case "chats": return .chats(try need(e.chats))
        case "chat": return .chat(try need(e.chat))
        case "skills": return .skills(try need(e.skills))
        case "delta": return .delta(chatId: try need(e.chatId), kind: try need(e.kind), text: try need(e.text))
        case "tool_start": return .toolStart(chatId: try need(e.chatId), callId: try need(e.callId), summary: try need(e.summary))
        case "permission_request":
            return .permissionRequest(Permission(chatId: try need(e.chatId), requestId: try need(e.requestId), name: try need(e.name), detail: try need(e.detail)))
        case "tool_end": return .toolEnd(chatId: try need(e.chatId), callId: try need(e.callId), ok: try need(e.ok), output: try need(e.output))
        case "turn_done": return .turnDone(chatId: try need(e.chatId), reason: try need(e.reason))
        case "error": return .error(chatId: e.chatId, code: try need(e.code), message: try need(e.message))
        default: return try need(nil)
        }
    }
}

public struct Permission: Sendable, Equatable {
    public let chatId, requestId, name, detail: String
}
