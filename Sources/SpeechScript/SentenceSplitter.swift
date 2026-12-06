import Foundation
import NaturalLanguage
import PaperModel

/// Splits `[Inline]` display text into sentence-sized `Range<Int>` character spans
/// and maps character spans back to `TextPosition` coordinates.
enum SentenceSplitter {

    static let maxSpokenCharacters = 300

    struct InlineSpan {
        let index: Int
        let inline: Inline
        let charStart: Int
        let charEnd: Int
        var charCount: Int { charEnd - charStart }
    }

    struct InlineIndexMap {
        let fullDisplayText: String
        let chars: [Character]
        let spans: [InlineSpan]

        init(inlines: [Inline]) {
            var joined = ""
            var builtSpans: [InlineSpan] = []
            var cursor = 0
            for (idx, inline) in inlines.enumerated() {
                let text = inline.displayText
                let count = text.count
                builtSpans.append(InlineSpan(index: idx, inline: inline, charStart: cursor, charEnd: cursor + count))
                joined += text
                cursor += count
            }
            self.fullDisplayText = joined
            self.chars = Array(joined)
            self.spans = builtSpans
        }

        var totalCharCount: Int { chars.count }

        func text(in range: Range<Int>) -> String {
            guard range.lowerBound >= 0, range.upperBound <= chars.count, range.lowerBound <= range.upperBound else {
                return ""
            }
            return String(chars[range])
        }

        func trimmedRange(_ range: Range<Int>) -> Range<Int>? {
            var lo = max(0, range.lowerBound)
            var hi = min(chars.count, range.upperBound)
            while lo < hi && chars[lo].isWhitespace {
                lo += 1
            }
            while hi > lo && chars[hi - 1].isWhitespace {
                hi -= 1
            }
            return lo < hi ? lo..<hi : nil
        }

        func textPositionRange(for range: Range<Int>, item: Int? = nil, row: Int? = nil) -> (start: TextPosition, end: TextPosition)? {
            guard range.lowerBound < range.upperBound,
                  let startPos = startPosition(at: range.lowerBound, item: item, row: row),
                  let endPos = endPosition(at: range.upperBound, item: item, row: row) else {
                return nil
            }
            return (startPos, endPos)
        }

        private func startPosition(at charOffset: Int, item: Int?, row: Int?) -> TextPosition? {
            for span in spans where span.charCount > 0 {
                if charOffset >= span.charStart && charOffset < span.charEnd {
                    return TextPosition(item: item, row: row, inline: span.index, offset: charOffset - span.charStart)
                }
            }
            return nil
        }

        private func endPosition(at charOffset: Int, item: Int?, row: Int?) -> TextPosition? {
            guard charOffset > 0 else { return nil }
            let lastIncluded = charOffset - 1
            for span in spans where span.charCount > 0 {
                if lastIncluded >= span.charStart && lastIncluded < span.charEnd {
                    return TextPosition(item: item, row: row, inline: span.index, offset: charOffset - span.charStart)
                }
            }
            return nil
        }

        /// True if `charOffset` falls strictly inside a non-`.text` inline (math, citation, crossRef, footnoteRef, link).
        func isInsideProtectedInline(_ charOffset: Int) -> Bool {
            for span in spans where span.charCount > 0 {
                if charOffset > span.charStart && charOffset < span.charEnd {
                    if case .text = span.inline {
                        return false
                    }
                    return true
                }
            }
            return false
        }
    }

    // MARK: - Sentence Splitting + Repair

    static func splitSentences(in map: InlineIndexMap) -> [Range<Int>] {
        let text = map.fullDisplayText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text

        // Precompute String.Index -> Character offset mapping in O(n)
        var charOffsetByStringIndex: [String.Index: Int] = [:]
        charOffsetByStringIndex.reserveCapacity(map.totalCharCount + 1)
        var idx = text.startIndex
        var offset = 0
        while idx <= text.endIndex {
            charOffsetByStringIndex[idx] = offset
            if idx == text.endIndex { break }
            idx = text.index(after: idx)
            offset += 1
        }

        var rawRanges: [Range<Int>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { tokenRange, _ in
            guard let lo = charOffsetByStringIndex[tokenRange.lowerBound],
                  let hi = charOffsetByStringIndex[tokenRange.upperBound],
                  let trimmed = map.trimmedRange(lo..<hi) else {
                return true
            }
            rawRanges.append(trimmed)
            return true
        }

        if rawRanges.isEmpty, let whole = map.trimmedRange(0..<map.totalCharCount) {
            return [whole]
        }

        return repairBadSplits(rawRanges, in: map)
    }

    private static let alwaysContinueAbbreviations: Set<String> = [
        "e.g.", "i.e.", "et al.",
        "fig.", "figs.", "eq.", "eqs.", "sec.", "secs.", "tab.", "tabs.",
        "ref.", "refs.", "vol.", "no.", "ch.", "app.", "alg.", "def.",
        "thm.", "prop.", "lem.", "cor.", "vs.", "approx.", "cf.",
        "dr.", "prof.", "mr.", "ms.", "mrs.", "st.", "inc.", "ltd.", "co."
    ]

    private static let conditionalAbbreviations: Set<String> = [
        "resp.", "etc."
    ]

    private static let nonInitialPrecedingWords: Set<String> = [
        "section", "appendix", "table", "figure", "part", "phase",
        "step", "class", "type", "group", "model", "algorithm",
        "theorem", "lemma", "corollary", "proposition", "definition",
        "case", "option", "experiment", "task"
    ]

    private static func repairBadSplits(_ ranges: [Range<Int>], in map: InlineIndexMap) -> [Range<Int>] {
        guard ranges.count > 1 else { return ranges }

        var merged: [Range<Int>] = [ranges[0]]
        for next in ranges.dropFirst() {
            let prev = merged[merged.count - 1]
            if shouldMerge(prev: prev, next: next, in: map) {
                merged[merged.count - 1] = prev.lowerBound..<next.upperBound
            } else {
                merged.append(next)
            }
        }
        return merged
    }

    private static func shouldMerge(prev: Range<Int>, next: Range<Int>, in map: InlineIndexMap) -> Bool {
        // Never split inside a non-.text inline (e.g. math, citation, crossRef, link)
        for span in map.spans where span.charCount > 0 {
            if case .text = span.inline { continue }
            if prev.upperBound > span.charStart && next.lowerBound < span.charEnd {
                return true
            }
        }

        let left = map.text(in: prev)
        let right = map.text(in: next)
        guard !left.isEmpty, !right.isEmpty else { return true }

        // Fragment starting with closing/trailing punctuation or mid-bracket
        if let first = right.first, ".,;:!?)]}".contains(first) {
            return true
        }
        if let last = left.last, "([".contains(last) {
            return true
        }

        let leftLower = left.lowercased()

        // 1. Abbreviations that never end a sentence ("et al.", "e.g.", "Fig.", etc.)
        for abbr in alwaysContinueAbbreviations {
            if leftLower.hasSuffix(abbr) && hasWordBoundaryBeforeSuffix(leftLower, suffix: abbr) {
                return true
            }
        }

        // 2. Conditional abbreviations ("etc.", "resp."): merge unless next starts a clear capitalized sentence
        for abbr in conditionalAbbreviations {
            if leftLower.hasSuffix(abbr) && hasWordBoundaryBeforeSuffix(leftLower, suffix: abbr) {
                if let rFirst = right.first, !rFirst.isUppercase {
                    return true
                }
            }
        }

        // 3. Decimals / section numbers (e.g., "0." + "05", "3." + "2")
        if left.hasSuffix("."),
           left.count >= 2,
           let beforeDot = left.dropLast().last, beforeDot.isNumber,
           let rightFirst = right.first, rightFirst.isNumber {
            return true
        }

        // 4. Author initials (e.g., "J." + "Smith", "A." + "B.")
        if left.hasSuffix("."),
           left.count >= 2 {
            let withoutDot = left.dropLast()
            if let initial = withoutDot.last, initial.isUppercase {
                let beforeInitial = withoutDot.dropLast()
                let isStandaloneInitial = beforeInitial.isEmpty || (!beforeInitial.last!.isLetter && !beforeInitial.last!.isNumber)
                if isStandaloneInitial {
                    let priorWord = beforeInitial
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .split(whereSeparator: { !$0.isLetter })
                        .last
                        .map { String($0).lowercased() } ?? ""
                    if !nonInitialPrecedingWords.contains(priorWord) {
                        return true
                    }
                }
            }
        }

        // 5. Unclosed parenthesis across the split when right contains its closing paren
        let leftOpenParens = left.filter { $0 == "(" }.count - left.filter { $0 == ")" }.count
        if leftOpenParens > 0, right.contains(")") {
            return true
        }

        return false
    }

    private static func hasWordBoundaryBeforeSuffix(_ s: String, suffix: String) -> Bool {
        let prefixCount = s.count - suffix.count
        guard prefixCount >= 0 else { return false }
        if prefixCount == 0 { return true }
        let idx = s.index(s.startIndex, offsetBy: prefixCount - 1)
        let ch = s[idx]
        return !ch.isLetter && !ch.isNumber
    }

    // MARK: - Length Chunking (<= ~300 spoken chars)

    static func splitIfTooLong(
        _ range: Range<Int>,
        in map: InlineIndexMap,
        maxLength: Int = maxSpokenCharacters,
        renderSpoken: (Range<Int>) -> String
    ) -> [Range<Int>] {
        guard let trimmed = map.trimmedRange(range) else { return [] }
        let spoken = renderSpoken(trimmed)
        guard spoken.count > maxLength else {
            return [trimmed]
        }

        let candidates = splitCandidates(in: trimmed, map: map)
        let targetLen = min(maxLength - 30, max(maxLength / 2, spoken.count / 2))
        // Estimate each half's spoken length from its share of the source text instead of
        // rendering every candidate: rendering runs the full normalizer, and long prose
        // sentences have dozens of candidates. The recursive calls below measure for real.
        let scale = Double(spoken.count) / Double(max(1, trimmed.count))
        func estimatedLength(_ r: Range<Int>) -> Int { Int((Double(r.count) * scale).rounded()) }

        for tier in candidates {
            guard !tier.isEmpty else { continue }
            var bestValidSplit: (mid: Int, score: Int)?
            var earliestSplit: Int?

            for mid in tier {
                guard let leftRange = map.trimmedRange(trimmed.lowerBound..<mid),
                      let rightRange = map.trimmedRange(mid..<trimmed.upperBound) else {
                    continue
                }
                let leftLen = estimatedLength(leftRange)
                let rightLen = estimatedLength(rightRange)
                guard leftLen >= 15 && rightLen >= 15 else { continue }

                if earliestSplit == nil {
                    earliestSplit = mid
                }

                if leftLen <= maxLength {
                    let distance = abs(leftLen - targetLen)
                    if bestValidSplit == nil || distance < bestValidSplit!.score {
                        bestValidSplit = (mid, distance)
                    }
                }
            }

            if let chosen = bestValidSplit?.mid ?? earliestSplit,
               let leftRange = map.trimmedRange(trimmed.lowerBound..<chosen),
               let rightRange = map.trimmedRange(chosen..<trimmed.upperBound) {
                return splitIfTooLong(leftRange, in: map, maxLength: maxLength, renderSpoken: renderSpoken)
                    + splitIfTooLong(rightRange, in: map, maxLength: maxLength, renderSpoken: renderSpoken)
            }
        }

        return [trimmed]
    }

    /// Returns candidate split character offsets grouped by priority tier:
    /// Tier 0: after `; ` or `: `
    /// Tier 1: after `, `
    /// Tier 2: before ` and `, ` or `, ` but `
    /// Tier 3: any space inside `.text` inlines
    private static func splitCandidates(in range: Range<Int>, map: InlineIndexMap) -> [[Int]] {
        var tier0: [Int] = []
        var tier1: [Int] = []
        var tier2: [Int] = []
        var tier3: [Int] = []

        for span in map.spans where span.charCount > 0 {
            guard case .text = span.inline else { continue }
            let lo = max(range.lowerBound, span.charStart)
            let hi = min(range.upperBound, span.charEnd)
            guard lo < hi else { continue }

            for pos in lo..<hi {
                let ch = map.chars[pos]
                if (ch == ";" || ch == ":") && pos + 1 < hi && map.chars[pos + 1].isWhitespace {
                    tier0.append(pos + 1)
                } else if ch == "," && pos + 1 < hi && map.chars[pos + 1].isWhitespace {
                    tier1.append(pos + 1)
                } else if ch == " " {
                    if matchesConjunction(at: pos, upperBound: hi, chars: map.chars) {
                        tier2.append(pos)
                    } else {
                        tier3.append(pos)
                    }
                }
            }
        }

        return [tier0, tier1, tier2, tier3]
    }

    private static func matchesConjunction(at spacePos: Int, upperBound: Int, chars: [Character]) -> Bool {
        for word in ["and", "but", "or"] {
            let wordChars = Array(word)
            let endPos = spacePos + 1 + wordChars.count
            guard endPos < upperBound else { continue }
            let slice = chars[(spacePos + 1)..<endPos]
            if String(slice).lowercased() == word && chars[endPos].isWhitespace {
                return true
            }
        }
        return false
    }
}
