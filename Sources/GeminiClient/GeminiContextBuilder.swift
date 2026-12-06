import Foundation
import PaperModel
import PaperQA

public struct GeminiPromptPlan: Sendable {
    public enum Mode: Sendable, Equatable { case fullPaper, retrieved }
    public let mode: Mode
    public let instructions: String
    public let contents: [GeminiContent]
    /// Numbered `[n]` sources. In full-paper mode this covers every passage; prune with `citedSources` after the answer.
    public let citations: [CitationSource]
    public let contextCharacters: Int
}

/// Chooses between sending the whole paper and BM25 top-k, and assembles the Gemini turns.
///
/// Layout for prefix caching: turn 1 is the paper (stable across questions), then a short model
/// acknowledgement, then recent history, then the new question.
public struct GeminiContextBuilder: Sendable {
    public let characterBudget: Int
    public let maxHistoryTurns: Int
    public let webSearch: Bool
    public let maxHistoryAnswerCharacters: Int
    public let retrievedTopK: Int

    public init(
        characterBudget: Int,
        maxHistoryTurns: Int = 4,
        webSearch: Bool = false,
        maxHistoryAnswerCharacters: Int = 1_500,
        retrievedTopK: Int = 60
    ) {
        self.characterBudget = characterBudget
        self.maxHistoryTurns = maxHistoryTurns
        self.webSearch = webSearch
        self.maxHistoryAnswerCharacters = maxHistoryAnswerCharacters
        self.retrievedTopK = retrievedTopK
    }

    /// Chunker settings for whole-paper context: larger passages keep `[n]` markers sparse.
    public static let chunker = PaperChunker(targetMinChars: 700, targetMaxChars: 1_500, includeReferences: false)

    public func instructions(mode: GeminiPromptPlan.Mode) -> String {
        var s = """
        You are a research assistant answering questions about one scientific paper.
        \(mode == .fullPaper
            ? "The first message contains the full paper in reading order, split into numbered passages [1], [2], ... Tables appear as 'Header: Value' rows and formulas as LaTeX."
            : "The first message contains the passages of the paper most relevant to the question, each numbered [1], [2], ...")
        Rules:
        - Ground claims about the paper in the passages and cite them inline as [n]. Use only passage numbers that exist, and put one number per bracket, like [3][7].
        - Never use bracketed numbers for anything else. Web sources are shown to the user automatically, so do not cite them with numbers.
        - If the paper does not cover the question, say so plainly instead of guessing.
        - Explain formulas in plain words; avoid raw LaTeX unless the user asks for it.
        - Be concise (a short paragraph or a few bullets) unless the user asks for more detail.
        """
        if webSearch {
            s += """

            - Google Search is available. Use it only when the question needs information outside the paper (related work, later results, background, definitions). Say clearly which statements come from the web and which come from the paper.
            """
        } else {
            s += "\n- Use only the paper. Do not use outside knowledge about its results."
        }
        return s
    }

    public func plan(
        paper: Paper,
        chunks: [PaperChunk],
        question: String,
        history: [QAHistoryTurn],
        pinnedBlockID: String?,
        fallbackResults: () -> [RetrievalResult]
    ) -> GeminiPromptPlan {
        let cleanQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let header = Self.header(for: paper)
        let recent = Array(history.suffix(maxHistoryTurns))
        let historyChars = recent.reduce(0) { $0 + $1.question.count + min($1.answer.count, maxHistoryAnswerCharacters) }

        let paperBody = Self.renderPassages(chunks)
        let total = header.count + paperBody.count + historyChars + cleanQuestion.count + 2_000

        if !chunks.isEmpty && total <= characterBudget {
            let contextText = header + "\n\nFull text of the paper, in reading order. Each passage starts with its number.\n\n" + paperBody
            var contents: [GeminiContent] = [
                GeminiContent(role: .user, text: contextText),
                GeminiContent(role: .model, text: "I have read the paper. What would you like to know?"),
            ]
            for turn in recent {
                contents.append(GeminiContent(role: .user, text: turn.question))
                contents.append(GeminiContent(role: .model, text: Self.clip(turn.answer, maxHistoryAnswerCharacters)))
            }
            var final = cleanQuestion
            if let pinnedBlockID, let n = chunks.firstIndex(where: { $0.blockIDs.contains(pinnedBlockID) }) {
                final = "(The user has selected passage [\(n + 1)] in the reader and the question is probably about it.)\n\n" + cleanQuestion
            }
            contents.append(GeminiContent(role: .user, text: final))

            let explicitRefs = TextTokenizer.parseExplicitReferences(in: cleanQuestion)
            let citations = chunks.enumerated().map { idx, chunk in
                Self.source(index: idx + 1, chunk: chunk, explicitRefs: explicitRefs, pinnedBlockID: pinnedBlockID)
            }
            return GeminiPromptPlan(
                mode: .fullPaper, instructions: instructions(mode: .fullPaper),
                contents: contents, citations: citations, contextCharacters: contextText.count
            )
        }

        // Over budget: BM25 top-k with the same [n] format, filling the budget instead of the on-device 4k window.
        let results = fallbackResults()
        let built = PromptBuilder(
            maxContextCharacters: max(20_000, characterBudget),
            maxExcerpts: retrievedTopK,
            maxHistoryExchanges: maxHistoryTurns,
            maxHistoryCharacters: 3_000
        ).build(
            paperTitle: paper.title, authors: paper.authors, question: cleanQuestion,
            results: results, history: recent, pinnedBlockID: pinnedBlockID
        )
        return GeminiPromptPlan(
            mode: .retrieved, instructions: instructions(mode: .retrieved),
            contents: [GeminiContent(role: .user, text: built.prompt)],
            citations: built.citations, contextCharacters: built.prompt.count
        )
    }

    // MARK: - Helpers

    static func header(for paper: Paper) -> String {
        var lines = ["Paper: \(paper.title)"]
        if !paper.authors.isEmpty {
            let shown = paper.authors.prefix(6).joined(separator: ", ")
            lines.append("Authors: \(shown)\(paper.authors.count > 6 ? " et al." : "")")
        }
        return lines.joined(separator: "\n")
    }

    static func renderPassages(_ chunks: [PaperChunk]) -> String {
        chunks.enumerated().map { idx, chunk in
            let meta = [
                chunk.sectionHeadingPath.isEmpty ? nil : chunk.sectionHeadingPath.joined(separator: " > "),
                chunk.pageIndex.map { "p. \($0 + 1)" },
            ].compactMap { $0 }
            let metaText = meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))"
            return "[\(idx + 1)]\(metaText)\n\(chunk.text)"
        }.joined(separator: "\n\n")
    }

    static func source(index: Int, chunk: PaperChunk, explicitRefs: [String], pinnedBlockID: String?) -> CitationSource {
        var primary = chunk.primaryBlockID
        if let pinnedBlockID, chunk.blockIDs.contains(pinnedBlockID) {
            primary = pinnedBlockID
        } else {
            for key in explicitRefs {
                if let specific = chunk.explicitBlockIDByKey[key] { primary = specific; break }
            }
        }
        return CitationSource(
            index: index, chunkID: chunk.id, blockIDs: chunk.blockIDs, primaryBlockID: primary,
            sectionHeadingPath: chunk.sectionHeadingPath, pageIndex: chunk.pageIndex,
            excerpt: clip(chunk.text, 320)
        )
    }

    static func clip(_ text: String, _ n: Int) -> String {
        text.count > n ? String(text.prefix(n - 1)) + "…" : text
    }

    /// Keep only the sources the answer actually cites (so qa.json stays small).
    public static func citedSources(in answer: String, from sources: [CitationSource]) -> [CitationSource] {
        CitationParser.extractCitations(from: answer, sources: sources).sorted { $0.index < $1.index }
    }
}
