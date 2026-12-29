import Foundation

/// A model on Hugging Face.
public struct HubModel: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let downloads, likes, params, contextLength: Int64
    public let tools, vision, gated: Bool
    /// The day of the last change, like 2026-12-01.
    public let updated: String

    public var owner: String { String(id.prefix { $0 != "/" }) }
    public var title: String { ModelName.short(id) }
    public var page: URL? { URL(string: "https://huggingface.co/\(id)") }
}

/// One size a model can be downloaded in.
public struct HubFile: Decodable, Sendable, Equatable, Identifiable {
    public let tag: String
    public let sizeBytes: Int64
    public var id: String { tag }

    public init(tag: String, sizeBytes: Int64) {
        (self.tag, self.sizeBytes) = (tag, sizeBytes)
    }

    /// What the compression costs, in a few words.
    public var quality: String {
        let quant = tag.uppercased().replacingOccurrences(of: "UD-", with: "")
        if quant.contains("F16") || quant.contains("F32") { return "Asli, tanpa kompresi" }
        guard let q = quant.firstIndex(of: "Q"), let bits = quant[quant.index(after: q)...].first?.wholeNumberValue else { return "" }
        switch bits {
        case ...2: return "Kualitas jauh menurun"
        case 3: return "Kualitas menurun"
        case 4: return "Seimbang"
        case 5, 6: return "Mendekati asli"
        default: return "Hampir sama dengan asli"
        }
    }
}

public struct HubSearch: Sendable, Equatable {
    public enum Sort: String, CaseIterable, Sendable { case trending, downloads, likes }
    public var query = ""
    public var sort = Sort.trending
    public var vision = false
    /// Only models likely to run on this Mac.
    public var fits = true

    public init() {}
}

/// What is known about the sizes of one model.
public enum HubDetail: Sendable, Equatable {
    case loading
    case files([HubFile])
    case failed(String)

    public func preview(memory: Int64) -> HubPreview? {
        guard case .files(let files) = self else { return nil }
        let sizes = files.map(\.sizeBytes)
        guard let least = sizes.min(), let most = sizes.max() else { return nil }
        let size = ModelFit.suggestion(in: files, memory: memory)?.sizeBytes ?? least
        return HubPreview(size: size, range: least < most ? least...most : nil)
    }
}

/// The sizes of a model in short: the one to pick, and the smallest to the largest.
public struct HubPreview: Sendable, Equatable {
    public let size: Int64
    public let range: ClosedRange<Int64>?
}

/// How a model of some size gets along with this Mac's memory. An estimate: the context needs room as well.
public enum ModelFit: Sendable, Equatable {
    case good, tight, tooBig

    /// Room for the context and the engine.
    private static let extra = 1.5e9

    public static func of(_ bytes: Int64, memory: Int64) -> ModelFit {
        let share = (Double(bytes) + extra) / Double(max(memory, 1))
        return share <= 0.6 ? .good : share <= 0.75 ? .tight : .tooBig
    }

    /// The most parameters, in billions, that fit at the usual four bits.
    public static func maxBillions(memory: Int64) -> Int {
        max(1, Int((Double(memory) * 0.75 - extra) / 0.6e9))
    }

    /// The size to suggest: the usual balance, or else the best that runs well.
    public static func suggestion(in files: [HubFile], memory: Int64) -> HubFile? {
        let good = files.filter { of($0.sizeBytes, memory: memory) == .good }
        for tag in ["Q4_K_M", "UD-Q4_K_XL", "UD-Q4_K_M", "Q4_K_S", "Q4_0"] {
            if let file = good.first(where: { $0.tag.uppercased() == tag }) { return file }
        }
        return good.max { $0.sizeBytes < $1.sizeBytes }
    }
}

public enum ModelName {
    /// `hf.co/unsloth/Qwen3-4B-GGUF:Q4_K_M` as people would say it: `Qwen3-4B Q4_K_M`.
    public static func short(_ name: String) -> String {
        guard name.contains("/") else { return name }
        let last = name.split(separator: "/").last.map(String.init) ?? name
        let parts = last.split(separator: ":", maxSplits: 1).map(String.init)
        var title = parts[0]
        if title.lowercased().hasSuffix("-gguf"), title.count > 5 { title.removeLast(5) }
        return parts.count > 1 ? "\(title) \(parts[1])" : title
    }

    public static func hub(_ id: String, tag: String) -> String { "hf.co/\(id):\(tag)" }
}

public struct ModelMove: Equatable, Sendable {
    public let target: String
    public var completed: Int64 = 0
    public var total: Int64 = 0
    public var fraction: Double? { total > 0 ? min(1, Double(completed) / Double(total)) : nil }
}

public struct Pull: Equatable, Sendable, Identifiable {
    public let name: String
    public var completed: Int64 = 0
    public var total: Int64 = 0
    /// What Ollama says it is doing.
    public var status = ""
    /// Why it ended early.
    public var failure: String?
    public var id: String { name }
    public var fraction: Double? { total > 0 ? min(1, Double(completed) / Double(total)) : nil }

    public enum Stage: Sendable, Equatable { case checking, finishing }

    /// The work left after the last byte; on a slow disk it takes minutes.
    public var stage: Stage? {
        if status.hasPrefix("verifying") { return .checking }
        if ["writing", "removing", "success"].contains(where: status.hasPrefix) { return .finishing }
        return nil
    }
}
