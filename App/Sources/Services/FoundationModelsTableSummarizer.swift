import Foundation
import PaperModel

#if canImport(FoundationModels)
import FoundationModels
#endif

actor FoundationModelsTableSummarizer: TableSummarizer {
    private static let maxRows = 30
    private static let maxSerializedChars = 2200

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

    func cachedSummary(table: Table, context: String) -> String? {
        guard !table.rows.isEmpty else { return nil }
        loadDiskCacheIfNeeded()
        let serialized = Self.serializeTable(table)
        guard !serialized.isEmpty else { return nil }
        let key = Self.cacheKey(serializedTable: serialized, context: context)
        if let hit = memoryCache[key] {
            return hit
        }
        return memoryCache[Self.fallbackKey(serializedTable: serialized)]
    }

    func summarize(table: Table, context: String) async -> String? {
        guard !table.rows.isEmpty else { return nil }

        let serialized = Self.serializeTable(table)
        guard !serialized.isEmpty else { return nil }

        loadDiskCacheIfNeeded()
        let key = Self.cacheKey(serializedTable: serialized, context: context)
        if let cached = memoryCache[key] {
            return cached
        }
        if let fallback = memoryCache[Self.fallbackKey(serializedTable: serialized)] {
            return fallback
        }

        guard FoundationModelsSupport.isAvailable else {
            return nil
        }

        guard let spoken = await FoundationModelsSupport.withTimeout(seconds: timeoutSeconds, operation: {
            await Self.generateWithFoundationModels(serializedTable: serialized, context: context)
        }) else {
            return nil
        }

        memoryCache[key] = spoken
        memoryCache[Self.fallbackKey(serializedTable: serialized)] = spoken
        persistDiskCache()
        return spoken
    }

    private static func generateWithFoundationModels(serializedTable: String, context: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                return nil
            }

            let trimmedContext = String(context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(320))
            let prompt: String
            if trimmedContext.isEmpty {
                prompt = """
                \(serializedTable)

                Summarize the main finding and key numbers in 1 to 2 short spoken sentences:
                """
            } else {
                prompt = """
                Surrounding text: \(trimmedContext)

                \(serializedTable)

                Summarize the main finding and key numbers in 1 to 2 short spoken sentences:
                """
            }

            let instructions = """
            You summarize scientific paper tables aloud for a listener who cannot see the screen.
            Respond in 1 to 2 short, natural spoken sentences stating the main finding with the key numbers.
            Round numbers sensibly for speech (for example, 82.8 instead of 82.80).
            Rules:
            - Plain spoken words only. Never output markdown, bullet points, pipes, LaTeX, backslashes, or footnote marks like dagger.
            - Do not repeat the caption word for word; state what the results show.
            """

            do {
                let session = LanguageModelSession(instructions: instructions)
                let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 120)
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
        let cleaned = FoundationModelsSupport.sanitizeForKokoro(raw)
        guard !cleaned.isEmpty,
              cleaned.rangeOfCharacter(from: .letters) != nil else {
            return nil
        }
        return cleaned
    }

    static func serializeTable(_ table: Table) -> String {
        guard !table.rows.isEmpty else { return "" }

        var lines: [String] = []
        let label = table.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let caption = cellText(table.caption)
        if !label.isEmpty && !caption.isEmpty {
            lines.append("\(label): \(caption)")
        } else if !caption.isEmpty {
            lines.append("Table: \(caption)")
        } else if !label.isEmpty {
            lines.append(label)
        }

        let headerCount: Int
        if table.headerRowCount > 0 {
            headerCount = min(table.headerRowCount, table.rows.count)
        } else if table.rows[0].allSatisfy(\.isHeader) {
            headerCount = 1
        } else {
            headerCount = 0
        }

        let cappedRows = Array(table.rows.prefix(maxRows))
        if headerCount > 0 {
            lines.append("Headers:")
            for row in cappedRows.prefix(headerCount) {
                let formatted = row.map { cellText($0.content) }.filter { !$0.isEmpty }.joined(separator: " | ")
                if !formatted.isEmpty {
                    lines.append(formatted)
                }
            }
        }

        let bodyRows = cappedRows.dropFirst(headerCount)
        if !bodyRows.isEmpty {
            let totalBody = max(0, table.rows.count - headerCount)
            if totalBody > bodyRows.count {
                lines.append("Rows (first \(bodyRows.count) of \(totalBody)):")
            } else {
                lines.append("Rows:")
            }
            var charBudget = lines.joined(separator: "\n").count
            for row in bodyRows {
                let formatted = row.map { cellText($0.content) }.filter { !$0.isEmpty }.joined(separator: " | ")
                guard !formatted.isEmpty else { continue }
                if charBudget + formatted.count + 1 > maxSerializedChars {
                    break
                }
                lines.append(formatted)
                charBudget += formatted.count + 1
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func cellText(_ inlines: [Inline]) -> String {
        var parts: [String] = []
        for inline in inlines {
            switch inline {
            case .text(let s, let style):
                if style.contains(.superscript), isShortFootnoteMark(s) { continue }
                parts.append(s)
            case .footnoteRef, .citation:
                continue
            case .math(_, let fallback):
                let trimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed == "†" || trimmed == "‡" { continue }
                parts.append(trimmed)
            case .crossRef(let d, _), .link(let d, _):
                parts.append(d)
            }
        }
        return parts.joined()
            .replacingOccurrences(of: "†", with: "")
            .replacingOccurrences(of: "‡", with: "")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isShortFootnoteMark(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 4 else { return false }
        if t.allSatisfy({ "*†‡§¶♯#".contains($0) }) { return true }
        if t.allSatisfy({ $0.isNumber || $0 == "," }) { return true }
        return t.count == 1 && t.first!.isLowercase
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

    private static func cacheKey(serializedTable: String, context: String) -> String {
        let shortCtx = String(context.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        return "summary::v1::\(FoundationModelsSupport.stableHash(serializedTable + "||" + shortCtx))"
    }

    private static func fallbackKey(serializedTable: String) -> String {
        "summary::v1::\(FoundationModelsSupport.stableHash(serializedTable))"
    }
}
