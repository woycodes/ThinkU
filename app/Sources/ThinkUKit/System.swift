import Foundation

public enum SystemMemory {
    /// Bytes in use (active, wired and compressed, as Activity Monitor counts) and installed.
    public static func read() -> (used: Int64, total: Int64) {
        let total = Int64(ProcessInfo.processInfo.physicalMemory)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, total) }
        var page: vm_size_t = 0
        host_page_size(mach_host_self(), &page)
        let pages = Int64(stats.internal_page_count) - Int64(stats.purgeable_count) + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        return (min(total, pages * Int64(page)), total)
    }
}

/// The `/skill` or `@file` word being typed at the end of the message.
public enum PromptToken: Equatable, Sendable {
    case skill(String)
    case file(String)

    private static func lastWord(_ draft: String) -> Substring {
        draft.split(separator: " ", omittingEmptySubsequences: false).flatMap { $0.split(separator: "\n", omittingEmptySubsequences: false) }.last ?? ""
    }

    public static func current(in draft: String) -> PromptToken? {
        let word = lastWord(draft)
        if word.hasPrefix("@") { return .file(String(word.dropFirst())) }
        // A skill is only recognised at the start of the message.
        if word.hasPrefix("/"), word.count == draft.count { return .skill(String(word.dropFirst())) }
        return nil
    }

    public static func replacing(in draft: String, with text: String) -> String {
        String(draft.dropLast(lastWord(draft).count)) + text + " "
    }
}

public enum FileIndex {
    private static let skipped: Set<String> = ["target", "node_modules", "build", "DerivedData"]

    public static func matches(in folder: String, query: String, limit: Int = 8) -> [String] {
        let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath()
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        var found: [String] = []
        var seen = 0
        for case let url as URL in walk {
            seen += 1
            if seen > 5000 { break }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                if skipped.contains(url.lastPathComponent) { walk.skipDescendants() }
                continue
            }
            let path = url.resolvingSymlinksInPath().pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
            if query.isEmpty || path.localizedCaseInsensitiveContains(query) {
                found.append(path)
                if found.count == limit { break }
            }
        }
        return found.sorted()
    }
}
