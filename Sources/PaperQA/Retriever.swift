import Foundation
import PaperModel
import SpeechScript

public struct RetrievalResult: Sendable, Hashable {
    public let chunk: PaperChunk
    public let score: Double
    public let matchedExplicitReference: Bool

    public init(chunk: PaperChunk, score: Double, matchedExplicitReference: Bool = false) {
        self.chunk = chunk
        self.score = score
        self.matchedExplicitReference = matchedExplicitReference
    }
}

/// BM25 retriever over `PaperChunk`s with stemming, stop words, bidirectional abbreviation expansion,
/// section-title boosts, and explicit reference matching ("Table 2", "Equation 3", "Section 4.1", "Figure 1").
public struct Retriever: Sendable {
    public let chunks: [PaperChunk]
    /// Short form -> long form (e.g. "SFT" -> "supervised fine-tuning").
    public let abbreviations: [String: String]

    private struct IndexedChunk: Sendable {
        let index: Int
        let termFreqs: [String: Int]
        let length: Int
        let headingTerms: Set<String>
        let explicitKeys: Set<String>
    }

    private let indexedChunks: [IndexedChunk]
    private let docFreqs: [String: Int]
    private let avgDocLength: Double
    private let k1: Double = 1.5
    private let b: Double = 0.75

    // Precomputed normalized abbreviation lookup
    private let shortToLongTokens: [String: [String]]
    private let longPhrasesToShort: [(words: [String], shortToken: String)]

    public init(
        paper: Paper,
        includeReferences: Bool = false,
        targetMinChars: Int = 500,
        targetMaxChars: Int = 900
    ) {
        let chunker = PaperChunker(
            targetMinChars: targetMinChars,
            targetMaxChars: targetMaxChars,
            includeReferences: includeReferences
        )
        let chunks = chunker.chunk(paper: paper)
        let definitions = AbbreviationExpander.collect(from: paper).definitions
        self.init(chunks: chunks, abbreviations: definitions)
    }

    public init(chunks: [PaperChunk], abbreviations: [String: String] = [:]) {
        self.chunks = chunks
        self.abbreviations = abbreviations

        var indexed: [IndexedChunk] = []
        indexed.reserveCapacity(chunks.count)
        var df: [String: Int] = [:]
        var totalLength = 0

        for (idx, chunk) in chunks.enumerated() {
            let tokens = TextTokenizer.tokenize(chunk.text)
            var tf: [String: Int] = [:]
            for tok in tokens {
                tf[tok, default: 0] += 1
            }
            for uniqueTerm in tf.keys {
                df[uniqueTerm, default: 0] += 1
            }
            totalLength += tokens.count

            let headingTokens = Set(chunk.sectionHeadingPath.flatMap { TextTokenizer.tokenize($0) })
            indexed.append(IndexedChunk(
                index: idx,
                termFreqs: tf,
                length: tokens.count,
                headingTerms: headingTokens,
                explicitKeys: Set(chunk.explicitTargetKeys)
            ))
        }

        self.indexedChunks = indexed
        self.docFreqs = df
        self.avgDocLength = chunks.isEmpty ? 1.0 : max(1.0, Double(totalLength) / Double(chunks.count))

        var s2l: [String: [String]] = [:]
        var l2s: [(words: [String], shortToken: String)] = []
        for (short, long) in abbreviations {
            let shortStem = TextTokenizer.stem(short.lowercased())
            let longTokens = TextTokenizer.tokenize(long)
            if !shortStem.isEmpty && !longTokens.isEmpty {
                s2l[shortStem, default: []].append(contentsOf: longTokens)
            }
            let phraseWords = TextTokenizer.normalizedPhraseWords(long)
            if !phraseWords.isEmpty && !shortStem.isEmpty {
                l2s.append((phraseWords, shortStem))
            }
        }
        self.shortToLongTokens = s2l
        self.longPhrasesToShort = l2s
    }

    public func retrieve(
        query: String,
        topK: Int = 6,
        pinnedBlockID: String? = nil
    ) -> [RetrievalResult] {
        guard !chunks.isEmpty, topK > 0 else { return [] }

        let baseTokens = TextTokenizer.tokenize(query)
        let explicitRefs = Set(TextTokenizer.parseExplicitReferences(in: query))

        // Generic qualifiers ("main", "key", "overall") should not overpower specific content terms
        // such as "contribution" vs "Main Results".
        let lowWeightQualifiers: Set<String> = ["main", "key", "primary", "major", "overall", "general"]

        // Build weighted query terms: original tokens (1.0 or 0.2 for qualifiers) + bidirectional abbreviation expansions (0.75)
        var queryWeights: [String: Double] = [:]
        for tok in baseTokens {
            let baseWeight = lowWeightQualifiers.contains(tok) ? 0.2 : 1.0
            queryWeights[tok] = max(queryWeights[tok] ?? 0, baseWeight)
            if let expanded = shortToLongTokens[tok] {
                for expTok in expanded {
                    queryWeights[expTok] = max(queryWeights[expTok] ?? 0, 0.75)
                }
            }
        }

        // Long form -> short form expansion
        let queryWords = TextTokenizer.normalizedPhraseWords(query)
        for (phraseWords, shortToken) in longPhrasesToShort {
            if Self.containsSubsequence(phraseWords, in: queryWords) {
                queryWeights[shortToken] = max(queryWeights[shortToken] ?? 0, 0.75)
            }
        }

        let n = Double(chunks.count)
        var scored: [(result: RetrievalResult, index: Int)] = []

        for item in indexedChunks {
            let chunk = chunks[item.index]
            let isPinned = pinnedBlockID.map { chunk.blockIDs.contains($0) } ?? false
            let matchedExplicit = !explicitRefs.isEmpty && !item.explicitKeys.isDisjoint(with: explicitRefs)

            var score = 0.0
            let docLen = Double(max(1, item.length))
            let lenNorm = 1.0 - b + b * (docLen / avgDocLength)

            for (term, weight) in queryWeights {
                let df = Double(docFreqs[term] ?? 0)
                let idf = log((n - df + 0.5) / (df + 0.5) + 1.0)

                if let tf = item.termFreqs[term], tf > 0 {
                    let tfDouble = Double(tf)
                    let bm25 = idf * (tfDouble * (k1 + 1.0)) / (tfDouble + k1 * lenNorm)
                    score += bm25 * weight
                }

                if item.headingTerms.contains(term) {
                    // Section-title match boost
                    score += max(0.8, idf) * 1.5 * weight
                }
            }

            if matchedExplicit {
                score += 1000.0
            }
            if isPinned {
                score += 2000.0
            }

            if score > 0 {
                scored.append((
                    RetrievalResult(
                        chunk: chunk,
                        score: score,
                        matchedExplicitReference: matchedExplicit || isPinned
                    ),
                    item.index
                ))
            }
        }

        scored.sort { lhs, rhs in
            if abs(lhs.result.score - rhs.result.score) > 1e-9 {
                return lhs.result.score > rhs.result.score
            }
            return lhs.index < rhs.index
        }

        return Array(scored.prefix(topK).map(\.result))
    }

    private static func containsSubsequence(_ needle: [String], in haystack: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        let limit = haystack.count - needle.count
        for start in 0...limit {
            var matched = true
            for offset in 0..<needle.count {
                let hStem = TextTokenizer.stem(haystack[start + offset])
                let nStem = TextTokenizer.stem(needle[offset])
                if haystack[start + offset] != needle[offset] && hStem != nStem {
                    matched = false
                    break
                }
            }
            if matched { return true }
        }
        return false
    }
}
