import Foundation

/// How hard the model should try.
public enum Effort: String, CaseIterable, Sendable {
    case low, medium, high, extra, max
    public var title: String { rawValue.capitalized }
}

public enum CoreCommand: Sendable, Equatable {
    case listModels, listChats, listSkills, listMCP
    case newChat(workdir: String?)
    case pullModel(name: String, size: Int64), cancelPull(name: String)
    case moveModels(path: String), cancelMove
    case searchHub(request: Int, HubSearch, maxBillions: Int?, next: String?), hubFiles(id: String)
    case openChat(chatId: String), deleteChat(chatId: String), stop(chatId: String)
    case renameChat(chatId: String, title: String)
    case setWorkdir(chatId: String, path: String?)
    case send(chatId: String, text: String, model: String, think: Bool, effort: Effort, files: [Attachment])
    case retry(chatId: String, model: String, think: Bool, effort: Effort)
    case addMCP(json: String), setMCPEnabled(name: String, enabled: Bool), deleteMCP(name: String)
    case getServer, restartServer, stopServer, memory
    case setServer(ServerSettings)
    case deleteModel(name: String)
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
        case .newChat(let folder): set("new_chat", ["workdir": folder as Any? ?? NSNull()])
        case .listMCP: set("list_mcp")
        case .addMCP(let json): set("add_mcp", ["text": json])
        case .setMCPEnabled(let name, let enabled): set("set_mcp_enabled", ["name": name, "enabled": enabled])
        case .deleteMCP(let name): set("delete_mcp", ["name": name])
        case .listSkills: set("list_skills")
        case .pullModel(let name, let size): set("pull_model", ["name": name, "size": size])
        case .cancelPull(let name): set("cancel_pull", ["name": name])
        case .moveModels(let path): set("move_models", ["path": path])
        case .cancelMove: set("cancel_move")
        case .searchHub(let request, let search, let most, let next):
            set("search_hub", ["request": request, "query": search.query, "sort": search.sort.rawValue, "vision": search.vision,
                               "max_billions": most as Any? ?? NSNull(), "next": next as Any? ?? NSNull()])
        case .hubFiles(let id): set("hub_files", ["id": id])
        case .openChat(let id): set("open_chat", ["chat_id": id])
        case .deleteChat(let id): set("delete_chat", ["chat_id": id])
        case .stop(let id): set("stop", ["chat_id": id])
        case .renameChat(let id, let title): set("rename_chat", ["chat_id": id, "title": title])
        case .setWorkdir(let id, let path): set("set_workdir", ["chat_id": id, "path": path as Any? ?? NSNull()])
        case .send(let id, let text, let model, let think, let effort, let files):
            set("send", ["chat_id": id, "text": text, "model": model, "think": think, "effort": effort.rawValue,
                         "files": files.map { ["name": $0.name, "mime": $0.mime, "data": $0.data?.base64EncodedString() ?? ""] }])
        case .retry(let id, let model, let think, let effort):
            set("retry", ["chat_id": id, "model": model, "think": think, "effort": effort.rawValue])
        case .getServer: set("get_server")
        case .restartServer: set("restart_server")
        case .stopServer: set("stop_server")
        case .memory: set("memory")
        case .deleteModel(let name): set("delete_model", ["name": name])
        case .setServer(let s):
            set("set_server", ["settings": [
                "port": s.port, "expose": s.expose, "models_dir": s.modelsDir, "context_length": s.contextLength,
                "keep_alive": s.keepAlive, "num_parallel": s.numParallel, "max_loaded": s.maxLoaded,
                "flash_attention": s.flashAttention, "kv_cache_type": s.kvCacheType, "auto_start": s.autoStart,
            ] as [String: Any]])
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
    public let supportsVision: Bool?
    public let alwaysThinks: Bool?
    public let numCtx: Int
    public var id: String { name }
    public var title: String { ModelName.short(name) }
}

public struct ChatSummary: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let updatedAt: Int64
    public let workdir: String?
}

public struct MCPServer: Decodable, Sendable, Equatable, Identifiable {
    public let name, target, status, error: String
    public let enabled: Bool
    public var id: String { name }

    /// The form's fields as the JSON other apps use. `secrets` has one `KEY=value` or `Header: value` per line.
    public static func json(name: String, target: String, secrets: String) -> String {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let web = target.hasPrefix("http://") || target.hasPrefix("https://")
        let pairs = secrets.split(whereSeparator: \.isNewline).compactMap { line -> (String, String)? in
            guard let cut = line.firstIndex(of: web ? ":" : "=") else { return nil }
            func trim(_ s: Substring) -> String { s.trimmingCharacters(in: .whitespaces) }
            return (trim(line[..<cut]), trim(line[line.index(after: cut)...]))
        }
        let values = Dictionary(pairs) { $1 }
        let words = split(target)
        let server: [String: Any] = web ? ["url": target, "headers": values]
            : ["command": words.first ?? "", "args": Array(words.dropFirst()), "env": values]
        let data = try? JSONSerialization.data(withJSONObject: ["mcpServers": [name.trimmingCharacters(in: .whitespaces): server]])
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    /// Words of a command line; quotes keep spaces.
    private static func split(_ line: String) -> [String] {
        var words: [String] = []
        var word: String?
        var quote: Character?
        for c in line {
            if c == quote { quote = nil }
            else if quote == nil, c == "\"" || c == "'" { quote = c; word = word ?? "" }
            else if quote == nil, c.isWhitespace { if let done = word { words.append(done) }; word = nil }
            else { word = (word ?? "") + String(c) }
        }
        if let word { words.append(word) }
        return words
    }
}

public struct SkillInfo: Decodable, Sendable, Equatable, Identifiable {
    public let name: String
    public let description: String
    public let enabled: Bool
    public var id: String { name }
}

public struct Stats: Decodable, Sendable, Equatable {
    public let promptTokens, outputTokens, loadMs, promptMs, evalMs, totalMs: Int
    public let numCtx: Int

    public var tokensPerSecond: Double? { evalMs > 0 ? Double(outputTokens) * 1000 / Double(evalMs) : nil }
    /// How much of the context window the last request and reply filled, 0...1.
    public var contextUsed: Double { numCtx > 0 ? min(1, Double(promptTokens + outputTokens) / Double(numCtx)) : 0 }
}

public struct ServerSettings: Decodable, Sendable, Equatable {
    public var port: Int
    public var expose: Bool
    public var modelsDir: String
    public var contextLength: Int
    public var keepAlive: String
    public var numParallel, maxLoaded: Int
    public var flashAttention: Bool
    public var kvCacheType: String
    public var autoStart: Bool
}

public struct ServerInfo: Sendable, Equatable {
    public let status, version, log: String
    public let settings: ServerSettings
}

public struct LoadedModel: Decodable, Sendable, Equatable, Identifiable {
    public let name: String
    public let size, sizeVram, contextLength: Int64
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
    public let stats: Stats?
    public let thinkingMs: Int?
    public let patch: String?
    public let attachments: [Attachment]?
}

public struct ToolCall: Decodable, Sendable {
    public struct Function: Decodable, Sendable {
        public let name: String
        /// The first telling argument, for the one-line label.
        public let target: String?
        enum Keys: String, CodingKey { case name, arguments }
        enum Argument: String, CodingKey { case path, command, pattern, url, query, description, id, name }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            name = try box.decode(String.self, forKey: .name)
            let args = try? box.nestedContainer(keyedBy: Argument.self, forKey: .arguments)
            target = [Argument.command, .pattern, .path, .url, .query, .description, .id, .name].lazy.compactMap { try? args?.decode(String.self, forKey: $0) }.first
        }
    }
    public let function: Function
}

public enum DeltaKind: String, Decodable, Sendable { case text, thinking }

public enum CoreEvent: Sendable {
    case models([ModelInfo])
    case pullProgress(name: String, status: String, completed: Int64, total: Int64)
    case pullDone(name: String, outcome: String, message: String)
    case hub(request: Int, models: [HubModel], next: String?, error: String?)
    case hubFiles(id: String, files: [HubFile], error: String?)
    case chats([ChatSummary])
    case chat(Chat)
    case skills([SkillInfo])
    case delta(chatId: String, kind: DeltaKind, text: String)
    case toolStart(chatId: String, callId: String, name: String, summary: String)
    case permissionRequest(Permission)
    case toolProgress(chatId: String, callId: String, line: String)
    case toolEnd(chatId: String, callId: String, ok: Bool, output: String, patch: String?)
    case mcp([MCPServer])
    case turnDone(chatId: String, reason: String)
    case reload(chatId: String)
    case moveProgress(completed: Int64, total: Int64)
    case moveDone(outcome: String, message: String)
    case error(chatId: String?, code: String, message: String)
    case phase(chatId: String, phase: String)
    case stats(chatId: String, Stats)
    case server(ServerInfo)
    case memory([LoadedModel])

    private struct Envelope: Decodable {
        let type: String
        let chats: [ChatSummary]?, chat: Chat?, skills: [SkillInfo]?, servers: [MCPServer]?
        let id, next, error, outcome: String?, request: Int?, files: [HubFile]?
        let name, status, chatId, text, callId, summary, requestId, detail, line, patch, output, reason, code, message: String?
        let kind: DeltaKind?
        let completed, total: Int64?
        let ok: Bool?
        let phase, log, version: String?
        let stats: Stats?
        let settings: ServerSettings?
    }

    public static func decode(_ data: Data) throws -> CoreEvent {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let e = try decoder.decode(Envelope.self, from: data)
        func need<T>(_ value: T?) throws -> T {
            guard let value else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "kolom hilang: \(e.type)")) }
            return value
        }
        struct Models<T: Decodable>: Decodable { let models: [T] }
        switch e.type {
        case "models": return .models(try decoder.decode(Models<ModelInfo>.self, from: data).models)
        case "memory": return .memory(try decoder.decode(Models<LoadedModel>.self, from: data).models)
        case "phase": return .phase(chatId: try need(e.chatId), phase: try need(e.phase))
        case "stats": return .stats(chatId: try need(e.chatId), try need(e.stats))
        case "server":
            return .server(ServerInfo(status: try need(e.status), version: try need(e.version), log: try need(e.log), settings: try need(e.settings)))
        case "pull_progress": return .pullProgress(name: try need(e.name), status: try need(e.status), completed: try need(e.completed), total: try need(e.total))
        case "move_progress": return .moveProgress(completed: try need(e.completed), total: try need(e.total))
        case "move_done": return .moveDone(outcome: try need(e.outcome), message: try need(e.message))
        case "pull_done": return .pullDone(name: try need(e.name), outcome: try need(e.outcome), message: try need(e.message))
        case "hub":
            return .hub(request: try need(e.request), models: try decoder.decode(Models<HubModel>.self, from: data).models, next: e.next, error: e.error)
        case "hub_files": return .hubFiles(id: try need(e.id), files: try need(e.files), error: e.error)
        case "chats": return .chats(try need(e.chats))
        case "chat": return .chat(try need(e.chat))
        case "skills": return .skills(try need(e.skills))
        case "delta": return .delta(chatId: try need(e.chatId), kind: try need(e.kind), text: try need(e.text))
        case "tool_start": return .toolStart(chatId: try need(e.chatId), callId: try need(e.callId), name: try need(e.name), summary: try need(e.summary))
        case "permission_request":
            return .permissionRequest(Permission(chatId: try need(e.chatId), requestId: try need(e.requestId), name: try need(e.name), detail: try need(e.detail)))
        case "tool_end": return .toolEnd(chatId: try need(e.chatId), callId: try need(e.callId), ok: try need(e.ok), output: try need(e.output), patch: e.patch)
        case "tool_progress": return .toolProgress(chatId: try need(e.chatId), callId: try need(e.callId), line: try need(e.line))
        case "mcp": return .mcp(try need(e.servers))
        case "reload": return .reload(chatId: try need(e.chatId))
        case "turn_done": return .turnDone(chatId: try need(e.chatId), reason: try need(e.reason))
        case "error": return .error(chatId: e.chatId, code: try need(e.code), message: try need(e.message))
        default: return try need(nil)
        }
    }
}

public struct Permission: Sendable, Equatable {
    public let chatId, requestId, name, detail: String
}
