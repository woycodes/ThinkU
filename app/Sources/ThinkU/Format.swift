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

    /// Sizes on disk, counted the way Finder does.
    static func file(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    /// "2,5–18,8 GB"; the unit is said once when both share it.
    static func range(_ range: ClosedRange<Int64>) -> String {
        func parts(_ n: Int64) -> (String, String) {
            n >= 1_000_000_000 ? (short(Double(n) / 1e9, tenthsBelow: 100), "GB") : (short(Double(n) / 1e6), "MB")
        }
        let (low, high) = (parts(range.lowerBound), parts(range.upperBound))
        return "\(low.0)\(low.1 == high.1 ? "" : " " + low.1)–\(high.0) \(high.1)"
    }

    /// 1.234.567 as "1,2 jt", in Indonesian.
    static func count(_ n: Int64) -> String {
        let (value, unit) = n >= 1_000_000 ? (Double(n) / 1e6, " jt") : n >= 1000 ? (Double(n) / 1e3, " rb") : (Double(n), "")
        return short(value) + unit
    }

    /// The way model names say it: 4.022.468.096 is "4B".
    static func parameters(_ n: Int64) -> String {
        n >= 1_000_000_000 ? short(Double(n) / 1e9) + "B" : short(Double(n) / 1e6) + "M"
    }

    private static func short(_ value: Double, tenthsBelow: Double = 10) -> String {
        value.formatted(.number.precision(.fractionLength(0...(value < tenthsBelow ? 1 : 0))).locale(Locale(identifier: "id")))
    }

    static func footer(_ s: Stats) -> String {
        var parts = [seconds(Double(s.totalMs) / 1000), "\(tokens(s.promptTokens)) masuk", "\(tokens(s.outputTokens)) keluar"]
        if let speed = s.tokensPerSecond { parts.append(String(format: "%.0f tok/s", speed)) }
        return parts.joined(separator: " · ")
    }
}
