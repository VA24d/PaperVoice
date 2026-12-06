import Foundation
import PaperModel
import SpeechScript

#if canImport(FoundationModels)
import FoundationModels
#endif

enum FoundationModelsSupport {
    static let defaultTimeoutSeconds: Double = 4.0

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
        }
        #endif
        return false
    }

    static func withTimeout<T: Sendable>(
        seconds: Double = defaultTimeoutSeconds,
        operation: @escaping @Sendable () async -> T?
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    static func sanitizeForKokoro(_ raw: String) -> String {
        var s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))

        // Remove common markdown formatting
        s = s.replacingOccurrences(of: #"\*{1,2}|`+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*[-*•]\s+"#, with: "", options: .regularExpression)

        // Remove footnote daggers and LaTeX syntax characters
        for ch in ["†", "‡", "$"] {
            s = s.replacingOccurrences(of: ch, with: "")
        }
        for ch in ["\\", "{", "}", "_", "^", "|"] {
            s = s.replacingOccurrences(of: ch, with: " ")
        }
        s = s.replacingOccurrences(
            of: #"(?i)\b(?:superscript\s+)?(?:double\s+)?dagger\b"#,
            with: "",
            options: .regularExpression
        )

        // Trim redundant trailing zeros on decimals for natural speech ("82.80" -> "82.8", "80.00" -> "80")
        s = s.replacingOccurrences(
            of: #"(?<!\d\.)(\b\d+\.\d*[1-9])0+(?![\d.])"#,
            with: "$1",
            options: .regularExpression
        )
        s = s.replacingOccurrences(
            of: #"(?<!\d\.)(\b\d+)\.0+(?![\d.])"#,
            with: "$1",
            options: .regularExpression
        )

        s = TextNormalizer.normalize(s)
        s = s.replacingOccurrences(of: #"\s+([.,;:!?])"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16, uppercase: false)
    }
}

actor FoundationModelsMathVerbalizer: MathVerbalizer {
    private let cacheFileURL: URL?
    private let timeoutSeconds: Double
    private var memoryCache: [String: String] = [:]
    private var hasLoadedDiskCache = false

    static var isModelAvailable: Bool {
        FoundationModelsSupport.isAvailable
    }

    init(cacheFileURL: URL? = nil, timeoutSeconds: Double = FoundationModelsSupport.defaultTimeoutSeconds) {
        self.cacheFileURL = cacheFileURL
        self.timeoutSeconds = timeoutSeconds
    }

    func cachedExplanation(latex: String, context: String) -> String? {
        let trimmedLatex = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLatex.isEmpty else { return nil }
        loadDiskCacheIfNeeded()
        let key = Self.cacheKey(latex: trimmedLatex, context: context)
        if let hit = memoryCache[key] {
            return hit
        }
        return memoryCache[Self.fallbackKey(latex: trimmedLatex)]
    }

    func verbalize(latex: String, context: String) async -> String? {
        let trimmedLatex = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLatex.isEmpty else { return nil }

        if let cached = cachedExplanation(latex: trimmedLatex, context: context) {
            return cached
        }

        guard FoundationModelsSupport.isAvailable else {
            return nil
        }

        guard let spoken = await FoundationModelsSupport.withTimeout(seconds: timeoutSeconds, operation: {
            await Self.generateWithFoundationModels(latex: trimmedLatex, context: context)
        }) else {
            return nil
        }

        let key = Self.cacheKey(latex: trimmedLatex, context: context)
        memoryCache[key] = spoken
        memoryCache[Self.fallbackKey(latex: trimmedLatex)] = spoken
        persistDiskCache()
        return spoken
    }

    private static func generateWithFoundationModels(latex: String, context: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                return nil
            }

            let trimmedContext = String(context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
            let prompt: String
            if trimmedContext.isEmpty {
                prompt = """
                Formula (LaTeX): \(latex)
                Explain this formula aloud in 1 to 2 short spoken sentences:
                """
            } else {
                prompt = """
                Surrounding text: \(trimmedContext)
                Formula (LaTeX): \(latex)
                Explain this formula aloud in 1 to 2 short spoken sentences:
                """
            }

            let instructions = """
            You are a lecturer explaining a displayed formula aloud so a listener understands what it means without seeing the page.
            Respond in 1 to 2 short, clear spoken sentences that name the quantities in words using the surrounding context (for example: "The SFT loss averages the negative log-probability of the valid reasoning over the n samples.").
            Rules:
            - Plain spoken words only. Never output LaTeX, backslashes, braces, subscripts, underscores, carets, or math symbols.
            - Never start with "Equation", "This equation", "The equation", or "This formula".
            - Write symbols like percent, less than, or divided by in words.
            """

            do {
                let session = LanguageModelSession(instructions: instructions)
                let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 110)
                let response = try await session.respond(to: prompt, options: options)
                return cleanOutput(response.content)
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    private static func cleanOutput(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(
            of: #"^(?i)equation\s*(?:\d+(?:\.\d+)*)?\s*[:.\-–—]\s*"#,
            with: "",
            options: .regularExpression
        )
        let cleaned = FoundationModelsSupport.sanitizeForKokoro(text)
        guard !cleaned.isEmpty,
              cleaned.rangeOfCharacter(from: .letters) != nil else {
            return nil
        }
        return cleaned
    }

    private func loadDiskCacheIfNeeded() {
        guard !hasLoadedDiskCache else { return }
        hasLoadedDiskCache = true
        guard let cacheFileURL,
              let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        memoryCache = decoded
    }

    private func persistDiskCache() {
        guard let cacheFileURL,
              let data = try? JSONEncoder().encode(memoryCache) else {
            return
        }
        try? data.write(to: cacheFileURL, options: .atomic)
    }

    private static func cacheKey(latex: String, context: String) -> String {
        let shortCtx = String(context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        return "explain::v2::\(latex)||\(shortCtx)"
    }

    private static func fallbackKey(latex: String) -> String {
        "explain::v2::\(latex)"
    }
}
