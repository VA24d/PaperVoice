import Foundation

/// A source excerpt numbered `[index]` that can jump back to block IDs in the reader.
public struct CitationSource: Codable, Sendable, Hashable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let chunkID: String
    public let blockIDs: [String]
    public let primaryBlockID: String
    public let sectionHeadingPath: [String]
    public let pageIndex: Int?
    public let excerpt: String

    public init(
        index: Int,
        chunkID: String,
        blockIDs: [String],
        primaryBlockID: String,
        sectionHeadingPath: [String],
        pageIndex: Int?,
        excerpt: String
    ) {
        self.index = index
        self.chunkID = chunkID
        self.blockIDs = blockIDs
        self.primaryBlockID = primaryBlockID
        self.sectionHeadingPath = sectionHeadingPath
        self.pageIndex = pageIndex
        self.excerpt = excerpt
    }

    public var sectionLabel: String {
        sectionHeadingPath.last ?? "Paper"
    }
}

/// One prior question/answer exchange passed into `PromptBuilder` for short multi-turn context.
public struct QAHistoryTurn: Codable, Sendable, Hashable {
    public let question: String
    public let answer: String

    public init(question: String, answer: String) {
        self.question = question
        self.answer = answer
    }
}

public struct BuiltPrompt: Sendable, Hashable {
    public let instructions: String
    public let prompt: String
    public let citations: [CitationSource]
    public let usedExcerptCount: Int

    public init(instructions: String, prompt: String, citations: [CitationSource], usedExcerptCount: Int) {
        self.instructions = instructions
        self.prompt = prompt
        self.citations = citations
        self.usedExcerptCount = usedExcerptCount
    }
}

/// Builds grounded system instructions + numbered excerpts `[1]...[k]` fitted to a character budget
/// suitable for on-device Foundation Models (~4096 tokens total).
public struct PromptBuilder: Sendable {
    public let maxContextCharacters: Int
    public let maxExcerpts: Int
    public let maxHistoryExchanges: Int
    public let maxHistoryCharacters: Int

    public static let defaultInstructions = """
    You are a research assistant answering questions about a single scientific paper using ONLY the provided excerpts.
    Rules:
    - Ground every claim in the excerpts and cite them inline as [1], [2], etc. Use only excerpt numbers that exist.
    - If the excerpts do not contain the answer, say plainly that the paper does not cover this. Never invent facts or use outside knowledge.
    - Keep answers concise (2 to 4 sentences) unless the user asks for more detail.
    - Explain mathematical formulas in plain words without raw LaTeX syntax.
    """

    public init(
        maxContextCharacters: Int = 4_800,
        maxExcerpts: Int = 6,
        maxHistoryExchanges: Int = 2,
        maxHistoryCharacters: Int = 850
    ) {
        self.maxContextCharacters = max(400, maxContextCharacters)
        self.maxExcerpts = max(1, maxExcerpts)
        self.maxHistoryExchanges = max(0, maxHistoryExchanges)
        self.maxHistoryCharacters = max(0, maxHistoryCharacters)
    }

    public func build(
        paperTitle: String,
        authors: [String] = [],
        question: String,
        results: [RetrievalResult],
        history: [QAHistoryTurn] = [],
        pinnedBlockID: String? = nil
    ) -> BuiltPrompt {
        let explicitRefs = TextTokenizer.parseExplicitReferences(in: question)

        var headerLines: [String] = ["Paper: \(paperTitle)"]
        if !authors.isEmpty {
            let shown = authors.prefix(4).joined(separator: ", ")
            let suffix = authors.count > 4 ? " et al." : ""
            headerLines.append("Authors: \(shown)\(suffix)")
        }
        let header = headerLines.joined(separator: "\n")

        let historyBlock = formatHistory(history)
        let cleanQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let questionBlock = "Question: \(cleanQuestion)"

        let fixedOverhead = header.count
            + (historyBlock.isEmpty ? 0 : historyBlock.count + 2)
            + questionBlock.count
            + 64 // section separators & prompt cue

        var remainingBudget = max(250, maxContextCharacters - fixedOverhead)
        var citations: [CitationSource] = []
        var excerptBlocks: [String] = []

        for result in results.prefix(maxExcerpts) {
            let chunk = result.chunk
            let index = citations.count + 1
            let metaParts: [String] = [
                chunk.sectionHeadingPath.isEmpty ? nil : chunk.sectionHeadingPath.joined(separator: " > "),
                chunk.pageIndex.map { "p. \($0 + 1)" },
            ].compactMap { $0 }
            let meta = metaParts.isEmpty ? "" : " (\(metaParts.joined(separator: ", ")))"

            let headerPrefix = "[\(index)]\(meta)\n"
            let rawEntry = headerPrefix + chunk.text

            if !excerptBlocks.isEmpty && rawEntry.count + 2 > remainingBudget {
                break
            }

            let fittedText: String
            let fittedEntry: String
            if rawEntry.count > remainingBudget {
                let allowedBody = max(120, remainingBudget - headerPrefix.count - 1)
                fittedText = truncatePreservingWord(chunk.text, maxChars: allowedBody)
                fittedEntry = headerPrefix + fittedText
            } else {
                fittedText = chunk.text
                fittedEntry = rawEntry
            }

            let primaryBlockID = choosePrimaryBlockID(
                chunk: chunk,
                explicitRefs: explicitRefs,
                pinnedBlockID: pinnedBlockID
            )

            citations.append(CitationSource(
                index: index,
                chunkID: chunk.id,
                blockIDs: chunk.blockIDs,
                primaryBlockID: primaryBlockID,
                sectionHeadingPath: chunk.sectionHeadingPath,
                pageIndex: chunk.pageIndex,
                excerpt: fittedText
            ))
            excerptBlocks.append(fittedEntry)
            remainingBudget -= (fittedEntry.count + 2)
            if remainingBudget <= 140 {
                break
            }
        }

        var promptSections: [String] = [header]
        if !historyBlock.isEmpty {
            promptSections.append(historyBlock)
        }
        if excerptBlocks.isEmpty {
            promptSections.append("Excerpts:\n(No matching excerpts were found in the paper for this question.)")
        } else {
            promptSections.append("Excerpts:\n" + excerptBlocks.joined(separator: "\n\n"))
        }
        promptSections.append(questionBlock)
        if excerptBlocks.isEmpty {
            promptSections.append("Tell the user plainly that the paper does not cover this question, without using any bracket citations like [0] or [1]:")
        } else {
            promptSections.append("Answer concisely based only on the excerpts, citing [n] inline:")
        }

        return BuiltPrompt(
            instructions: Self.defaultInstructions,
            prompt: promptSections.joined(separator: "\n\n"),
            citations: citations,
            usedExcerptCount: citations.count
        )
    }

    private func choosePrimaryBlockID(
        chunk: PaperChunk,
        explicitRefs: [String],
        pinnedBlockID: String?
    ) -> String {
        if let pinnedBlockID, chunk.blockIDs.contains(pinnedBlockID) {
            return pinnedBlockID
        }
        for key in explicitRefs {
            if let specific = chunk.explicitBlockIDByKey[key] {
                return specific
            }
        }
        return chunk.primaryBlockID
    }

    private func formatHistory(_ history: [QAHistoryTurn]) -> String {
        guard maxHistoryExchanges > 0, maxHistoryCharacters > 0, !history.isEmpty else {
            return ""
        }
        let recent = Array(history.suffix(maxHistoryExchanges))
        var lines: [String] = []
        var used = 0

        for (idx, turn) in recent.enumerated() {
            let qMax = idx == recent.count - 1 ? 160 : 120
            let aMax = idx == recent.count - 1 ? 260 : 180
            let q = truncatePreservingWord(cleanSingleLine(turn.question), maxChars: qMax)
            let a = truncatePreservingWord(cleanSingleLine(turn.answer), maxChars: aMax)
            let entry = "Q: \(q)\nA: \(a)"
            if used + entry.count + 1 > maxHistoryCharacters {
                let remaining = maxHistoryCharacters - used
                if remaining > 60 {
                    lines.append(truncatePreservingWord(entry, maxChars: remaining))
                }
                break
            }
            lines.append(entry)
            used += entry.count + 1
        }

        guard !lines.isEmpty else { return "" }
        return "Recent conversation:\n" + lines.joined(separator: "\n")
    }

    private func cleanSingleLine(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func truncatePreservingWord(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars, maxChars > 4 else { return text }
        let prefix = text.prefix(maxChars - 1)
        if let space = prefix.lastIndex(of: " "), text.distance(from: text.startIndex, to: space) > maxChars / 2 {
            return String(prefix[..<space]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return String(prefix).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
