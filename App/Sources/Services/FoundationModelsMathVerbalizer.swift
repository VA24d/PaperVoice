import Foundation
import PaperModel

#if canImport(FoundationModels)
import FoundationModels
#endif

actor FoundationModelsMathVerbalizer: MathVerbalizer {
    private let cacheFileURL: URL?
    private var memoryCache: [String: String] = [:]
    private var hasLoadedDiskCache = false

    init(cacheFileURL: URL? = nil) {
        self.cacheFileURL = cacheFileURL
    }

    func verbalize(latex: String, context: String) async -> String? {
        let trimmedLatex = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLatex.isEmpty else { return nil }

        loadDiskCacheIfNeeded()

        let cacheKey = Self.cacheKey(latex: trimmedLatex, context: context)
        if let cached = memoryCache[cacheKey] {
            return cached
        }
        if let fallbackCached = memoryCache[trimmedLatex] {
            return fallbackCached
        }

        guard let spoken = await generateWithFoundationModels(latex: trimmedLatex, context: context) else {
            return nil
        }

        memoryCache[cacheKey] = spoken
        memoryCache[trimmedLatex] = spoken
        persistDiskCache()
        return spoken
    }

    private func generateWithFoundationModels(latex: String, context: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                return nil
            }

            let trimmedContext = String(context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280))
            let prompt: String
            if trimmedContext.isEmpty {
                prompt = """
                Turn this LaTeX math into how a professor would read it aloud. Keep it short, natural, and plain spoken words only (no LaTeX, no markdown, no quotes):
                \(latex)
                """
            } else {
                prompt = """
                Turn this LaTeX math into how a professor would read it aloud. Keep it short, natural, and plain spoken words only (no LaTeX, no markdown, no quotes).
                Surrounding context: \(trimmedContext)
                LaTeX: \(latex)
                """
            }

            do {
                let session = LanguageModelSession(
                    instructions: "Convert LaTeX formulas into concise, accurate spoken English suitable for text-to-speech."
                )
                let response = try await session.respond(to: prompt)
                let cleaned = response.content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                return cleaned.isEmpty ? nil : cleaned
            } catch {
                return nil
            }
        }
        #endif
        return nil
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
        let shortCtx = context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)
        return "\(latex)||\(shortCtx)"
    }
}
