import Foundation
import ThinkUKit

enum Format {
    static func seconds(_ s: Double) -> String {
        s < 60 ? String(format: "%.1fs", s) : "\(Int(s) / 60)m \(Int(s) % 60)s"
    }

    static func tokens(_ n: Int) -> String {
        n < 1000 ? "\(n)" : String(format: "%.1fk", Double(n) / 1000)
    }

    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .memory)
    }

    static func footer(_ s: Stats) -> String {
        var parts = [seconds(Double(s.totalMs) / 1000), "\(tokens(s.promptTokens)) masuk", "\(tokens(s.outputTokens)) keluar"]
        if let speed = s.tokensPerSecond { parts.append(String(format: "%.0f tok/s", speed)) }
        return parts.joined(separator: " · ")
    }
}
