import Foundation

/// The chats that work in one folder: a branch of the history, with its chats as twigs.
public struct ChatFolder: Identifiable, Equatable, Sendable {
    public let path: String?
    public let name: String
    public let chats: [ChatSummary]
    public var id: String { path ?? "" }

    /// `chats` come newest first, and so do the folders.
    public static func group(_ chats: [ChatSummary]) -> [ChatFolder] {
        var order: [String?] = []
        var members: [String?: [ChatSummary]] = [:]
        for chat in chats {
            if members[chat.workdir] == nil { order.append(chat.workdir) }
            members[chat.workdir, default: []].append(chat)
        }
        func last(_ path: String) -> String { (path as NSString).lastPathComponent }
        let names = Dictionary(grouping: order.compactMap { $0 }, by: last)
        return order.map { path in
            guard let path else { return ChatFolder(path: nil, name: "Tanpa folder", chats: members[nil] ?? []) }
            let parent = last((path as NSString).deletingLastPathComponent)
            let name = (names[last(path)]?.count ?? 0) > 1 ? "\(last(path)) (\(parent))" : last(path)
            return ChatFolder(path: path, name: name, chats: members[path] ?? [])
        }
    }
}
