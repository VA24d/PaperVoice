import Foundation
import Observation
import PaperModel

#if canImport(FoundationModels)
import FoundationModels
#endif

private actor SerialSummaryRunner {
    func generate(
        prompt: String,
        instructions: String,
        generator: @Sendable (String, String) async -> String?
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        return await generator(prompt, instructions)
    }
}

@Observable
@MainActor
final class SectionSummaryService {
    static let paperSummaryKey = "__paper__"
    private static let maxSectionInputCharacters = 3_500
    private static let maxAbstractInputCharacters = 1_800
    private static let maxConclusionInputCharacters = 1_800
    private static let minimumInputCharacters = 140

    private(set) var summariesByKey: [String: String] = [:]
    private(set) var loadingKeys: Set<String> = []
    private(set) var failedKeys: Set<String> = []

    let paperID: UUID
    private let cacheFileURL: URL
    private let availabilityCheck: @Sendable () -> Bool
    private let generator: @Sendable (_ prompt: String, _ instructions: String) async -> String?
    private let runner = SerialSummaryRunner()
    private var inFlightTasks: [String: Task<Void, Never>] = [:]

    nonisolated static var isModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
        }
        #endif
        return false
    }

    init(
        paperID: UUID,
        paperDirectory: URL,
        availabilityCheck: @escaping @Sendable () -> Bool = { SectionSummaryService.isModelAvailable },
        generator: (@Sendable (_ prompt: String, _ instructions: String) async -> String?)? = nil
    ) {
        self.paperID = paperID
        self.cacheFileURL = paperDirectory.appendingPathComponent("summaries.json")
        self.availabilityCheck = availabilityCheck
        self.generator = generator ?? { prompt, instructions in
            await Self.generateWithFoundationModels(prompt: prompt, instructions: instructions)
        }
        loadDiskCache()
    }

    var isAvailable: Bool {
        availabilityCheck()
    }

    func summary(for key: String) -> String? {
        summariesByKey[key]
    }

    func isLoading(key: String) -> Bool {
        loadingKeys.contains(key)
    }

    func hasFailed(key: String) -> Bool {
        failedKeys.contains(key)
    }

    func canShowPaperSummary(for paper: Paper) -> Bool {
        guard isAvailable else { return false }
        if summariesByKey[Self.paperSummaryKey] != nil { return true }
        if failedKeys.contains(Self.paperSummaryKey) { return false }
        return extractPaperSummaryInputs(from: paper) != nil
    }

    func canShowSectionSummary(headingBlock: Block, sectionBlocks: [Block]) -> Bool {
        guard isAvailable else { return false }
        guard Self.shouldSummarizeSection(headingBlock: headingBlock) else { return false }
        if summariesByKey[headingBlock.id] != nil { return true }
        if failedKeys.contains(headingBlock.id) { return false }
        return extractSectionText(from: sectionBlocks).count >= Self.minimumInputCharacters
    }

    func ensurePaperSummary(for paper: Paper) {
        let key = Self.paperSummaryKey
        guard isAvailable else { return }
        guard summariesByKey[key] == nil,
              !failedKeys.contains(key),
              inFlightTasks[key] == nil else {
            return
        }
        guard let inputs = extractPaperSummaryInputs(from: paper) else { return }

        var parts: [String] = ["Title: \(paper.title)"]
        if !inputs.abstract.isEmpty {
            parts.append("Abstract:\n\(inputs.abstract)")
        }
        if !inputs.conclusion.isEmpty {
            parts.append("Conclusion:\n\(inputs.conclusion)")
        }

        let prompt = """
        Summarize this scientific paper in one concise, plain-English paragraph (3 to 4 sentences) covering the problem, approach, and main result. Use plain prose only with no markdown, bullet points, or preamble.

        \(parts.joined(separator: "\n\n"))
        """
        let instructions = "Summarize scientific research papers accurately and concisely in plain English."
        enqueueGeneration(key: key, prompt: prompt, instructions: instructions)
    }

    func ensureSectionSummary(headingBlock: Block, sectionBlocks: [Block]) {
        let key = headingBlock.id
        guard isAvailable else { return }
        guard Self.shouldSummarizeSection(headingBlock: headingBlock) else { return }
        guard summariesByKey[key] == nil,
              !failedKeys.contains(key),
              inFlightTasks[key] == nil else {
            return
        }

        let sectionText = extractSectionText(from: sectionBlocks)
        guard sectionText.count >= Self.minimumInputCharacters else { return }

        let headingTitle: String
        if case .heading(_, let number, let text) = headingBlock.kind {
            headingTitle = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            headingTitle = "Section"
        }

        let prompt = """
        Summarize this section of a scientific paper in 1 to 2 concise sentences in plain English. Capture the core point or finding directly, with no markdown, no bullets, and no filler preamble.

        Section: \(headingTitle)
        Content:
        \(sectionText)
        """
        let instructions = "Summarize scientific paper sections into 1 to 2 crisp, accurate plain-English sentences."
        enqueueGeneration(key: key, prompt: prompt, instructions: instructions)
    }

    func cancelAll() {
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
        loadingKeys.removeAll()
    }

    // MARK: - Private Generation & Caching

    private func enqueueGeneration(key: String, prompt: String, instructions: String) {
        loadingKeys.insert(key)
        let runner = self.runner
        let gen = self.generator

        inFlightTasks[key] = Task { [weak self] in
            let output = await runner.generate(prompt: prompt, instructions: instructions, generator: gen)
            guard let self, !Task.isCancelled else { return }

            self.inFlightTasks.removeValue(forKey: key)
            self.loadingKeys.remove(key)

            if let output, !output.isEmpty {
                self.summariesByKey[key] = output
                self.failedKeys.remove(key)
                self.persistDiskCache()
            } else {
                self.failedKeys.insert(key)
            }
        }
    }

    private func loadDiskCache() {
        guard let data = try? Data(contentsOf: cacheFileURL),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        summariesByKey = decoded
    }

    private func persistDiskCache() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(summariesByKey) else { return }
        try? data.write(to: cacheFileURL, options: .atomic)
    }

    // MARK: - Text Extraction

    private static func shouldSummarizeSection(headingBlock: Block) -> Bool {
        if headingBlock.role == .references || headingBlock.role == .acknowledgements || headingBlock.role == .abstract {
            return false
        }
        guard case .heading(_, _, let text) = headingBlock.kind else { return false }
        let normalized = text
            .lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".:")))
        if normalized == "abstract" || normalized == "references" || normalized == "bibliography" {
            return false
        }
        if normalized.hasPrefix("acknowledg") {
            return false
        }
        return true
    }

    private func extractPaperSummaryInputs(from paper: Paper) -> (abstract: String, conclusion: String)? {
        var abstractBlocks: [Block] = []
        var inAbstractHeading = false
        for block in paper.blocks {
            if case .heading(let level, _, let text) = block.kind, level <= 1 {
                let norm = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                inAbstractHeading = (block.role == .abstract || norm == "abstract")
                continue
            }
            if block.role == .abstract || inAbstractHeading {
                abstractBlocks.append(block)
            }
        }

        // Group body sections by level-1 heading to find Conclusion (or last body section).
        var bodySections: [(title: String, blocks: [Block])] = []
        var currentTitle: String?
        var currentBlocks: [Block] = []
        for block in paper.blocks {
            if case .heading(let level, _, let text) = block.kind, level <= 1 {
                if let title = currentTitle {
                    bodySections.append((title, currentBlocks))
                }
                if block.role == .body {
                    currentTitle = text
                    currentBlocks = []
                } else {
                    currentTitle = nil
                    currentBlocks = []
                }
            } else if currentTitle != nil && block.role == .body {
                currentBlocks.append(block)
            }
        }
        if let title = currentTitle {
            bodySections.append((title, currentBlocks))
        }

        let conclusionKeywords = ["conclusion", "conclusions", "concluding", "summary and future", "discussion and conclusion"]
        let conclusionSection = bodySections.last { section in
            let lower = section.title.lowercased()
            return conclusionKeywords.contains(where: { lower.contains($0) })
        } ?? bodySections.last(where: { section in
            !section.title.lowercased().contains("abstract")
        })

        let abstractRaw = joinProse(from: abstractBlocks)
        let conclusionRaw = joinProse(from: conclusionSection?.blocks ?? [])

        let abstractCapped = Self.capText(abstractRaw, maxCharacters: Self.maxAbstractInputCharacters)
        let conclusionCapped = Self.capText(conclusionRaw, maxCharacters: Self.maxConclusionInputCharacters)

        guard (abstractCapped.count + conclusionCapped.count) >= Self.minimumInputCharacters else {
            return nil
        }
        return (abstractCapped, conclusionCapped)
    }

    private func extractSectionText(from blocks: [Block]) -> String {
        let raw = joinProse(from: blocks)
        return Self.capText(raw, maxCharacters: Self.maxSectionInputCharacters)
    }

    private func joinProse(from blocks: [Block]) -> String {
        var snippets: [String] = []
        for block in blocks {
            switch block.kind {
            case .heading(let level, _, let text) where level >= 2:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { snippets.append(trimmed + ".") }
            case .paragraph(let inlines):
                let text = inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { snippets.append(text) }
            case .list(_, let items):
                for item in items {
                    let text = item.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { snippets.append(text) }
                }
            case .figure(let fig):
                let cap = fig.caption.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cap.isEmpty { snippets.append(cap) }
            case .table(let tbl):
                let cap = tbl.caption.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cap.isEmpty { snippets.append(cap) }
            default:
                break
            }
        }
        return snippets
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func capText(_ text: String, maxCharacters: Int) -> String {
        guard text.count > maxCharacters else { return text }
        let prefix = text.prefix(maxCharacters)
        if let lastSpace = prefix.lastIndex(of: " ") {
            return String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return String(prefix)
    }

    private nonisolated static func generateWithFoundationModels(
        prompt: String,
        instructions: String
    ) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                return nil
            }
            do {
                let session = LanguageModelSession(instructions: instructions)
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
}
