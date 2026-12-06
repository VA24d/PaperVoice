import Foundation

/// One Gemini model from `GET /v1beta/models`.
public struct GeminiModelInfo: Codable, Sendable, Hashable, Identifiable {
    /// Bare id such as `gemini-2.5-flash` (no `models/` prefix).
    public let id: String
    public let displayName: String
    public let inputTokenLimit: Int?
    public let outputTokenLimit: Int?

    public init(id: String, displayName: String, inputTokenLimit: Int? = nil, outputTokenLimit: Int? = nil) {
        self.id = id
        self.displayName = displayName
        self.inputTokenLimit = inputTokenLimit
        self.outputTokenLimit = outputTokenLimit
    }

    public var isFlash: Bool { id.contains("flash") }
    public var isPro: Bool { id.contains("pro") }

    /// Version number parsed from ids like `gemini-2.5-flash`, nil for aliases such as `gemini-flash-latest`.
    public var version: Double? {
        guard let r = id.range(of: #"gemini-(\d+(?:\.\d+)?)"#, options: .regularExpression) else { return nil }
        let digits = id[r].dropFirst("gemini-".count)
        return Double(digits)
    }

    public var isPreview: Bool { id.contains("preview") || id.contains("exp") }
}

public enum GeminiModelCatalog {
    /// Last resort when the models list cannot be fetched. The live list always wins.
    public static let fallbackModelID = "gemini-flash-latest"
    public static let fallbackInputTokenLimit = 1_000_000

    private static let excludedFragments = [
        "lite", "image", "tts", "audio", "live", "embedding", "aqa", "imagen", "veo",
        "robotics", "computer-use", "learnlm", "vision", "customtools", "thinking-exp",
    ]

    /// Parses a models-list response page. Keeps only chat-capable Gemini models.
    public static func parse(_ data: Data) throws -> (models: [GeminiModelInfo], nextPageToken: String?) {
        struct Page: Decodable {
            struct Item: Decodable {
                let name: String
                let displayName: String?
                let inputTokenLimit: Int?
                let outputTokenLimit: Int?
                let supportedGenerationMethods: [String]?
            }
            let models: [Item]?
            let nextPageToken: String?
        }
        let page = try JSONDecoder().decode(Page.self, from: data)
        var out: [GeminiModelInfo] = []
        for item in page.models ?? [] {
            guard item.supportedGenerationMethods?.contains("generateContent") == true else { continue }
            let id = item.name.hasPrefix("models/") ? String(item.name.dropFirst(7)) : item.name
            guard id.hasPrefix("gemini") else { continue }
            let lower = id.lowercased()
            guard !excludedFragments.contains(where: { lower.contains($0) }) else { continue }
            out.append(GeminiModelInfo(
                id: id,
                displayName: (item.displayName?.isEmpty == false ? item.displayName! : id),
                inputTokenLimit: item.inputTokenLimit,
                outputTokenLimit: item.outputTokenLimit
            ))
        }
        let token = (page.nextPageToken?.isEmpty == false) ? page.nextPageToken : nil
        return (out, token)
    }

    /// Newest first: higher version, then stable over preview, then flash before pro within a version.
    public static func sorted(_ models: [GeminiModelInfo]) -> [GeminiModelInfo] {
        models.sorted { a, b in
            let va = a.version ?? 0, vb = b.version ?? 0
            if va != vb { return va > vb }
            if a.isPreview != b.isPreview { return !a.isPreview }
            if a.isFlash != b.isFlash { return a.isFlash }
            return a.id < b.id
        }
    }

    /// The newest flash model (stable preferred); falls back to the newest model of any kind, then nil.
    public static func defaultModel(in models: [GeminiModelInfo]) -> GeminiModelInfo? {
        let ordered = sorted(models)
        return ordered.first(where: { $0.isFlash && $0.version != nil }) ?? ordered.first(where: \.isFlash) ?? ordered.first
    }

    /// Character budget for the whole-paper prompt, derived from the model's input token limit.
    /// Uses a conservative 2.8 chars/token (LaTeX and tables tokenise worse than prose), a safety margin
    /// for history, instructions and the answer, and an absolute cap so a single question stays fast and cheap.
    public static func contextCharacterBudget(inputTokenLimit: Int?, hardCap: Int = 1_200_000) -> Int {
        let tokens = inputTokenLimit ?? fallbackInputTokenLimit
        let chars = Int(Double(tokens) * 2.8 * 0.85) - 24_000
        return max(20_000, min(chars, hardCap))
    }
}
