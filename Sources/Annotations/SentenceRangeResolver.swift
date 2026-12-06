import Foundation
import NaturalLanguage
import PaperModel

/// Resolves sentence boundaries using the exact same sentence-splitting rules as `SpeechScript`
/// so "highlight this sentence" and "highlight the sentence being spoken" align cleanly.
public enum SentenceRangeResolver {

    public struct SentenceSpan: Sendable, Equatable {
        public let start: BlockTextPosition
        public let end: BlockTextPosition
        public let charRange: Range<Int>
        public let text: String
    }

    // MARK: - Sentence Ranges for Inline Arrays & Blocks

    /// Returns all sentence spans within an `[Inline]` array (paragraph, list item, caption, table cell, reference).
    public static func sentenceRanges(
        in inlines: [Inline],
        blockID: String,
        item: Int? = nil,
        row: Int? = nil,
        column: Int? = nil
    ) -> [SentenceSpan] {
        let map = InlineIndexMap(inlines: inlines)
        let ranges = splitSentences(in: map)
        return ranges.compactMap { charRange in
            guard let posRange = map.textPositionRange(for: charRange, item: item, row: row) else {
                return nil
            }
            let start = BlockTextPosition(blockID: blockID, position: posRange.start, column: column)
            let end = BlockTextPosition(blockID: blockID, position: posRange.end, column: column)
            return SentenceSpan(
                start: start,
                end: end,
                charRange: charRange,
                text: map.text(in: charRange)
            )
        }
    }

    /// Returns the sentence `AnnotationAnchor` at `position` inside `paper` (in reading order).
    /// Atomic blocks (equations, code, figures without caption range) return a whole-block anchor.
    public static func sentenceAnchor(at position: BlockTextPosition, in paper: Paper) -> AnnotationAnchor? {
        let ordered = paper.inReadingOrder()
        guard let block = ordered.blocks.first(where: { $0.id == position.blockID }) else {
            return nil
        }

        switch block.kind {
        case .equation, .code:
            return AnnotationAnchor.makeWholeBlock(blockID: block.id, in: ordered)

        case .heading:
            return AnnotationAnchor.makeWholeBlock(blockID: block.id, in: ordered)

        case .figure(let fig):
            if fig.caption.isEmpty {
                return AnnotationAnchor.makeWholeBlock(blockID: block.id, in: ordered)
            }
            return sentenceAnchorInInlines(
                fig.caption,
                blockID: block.id,
                item: nil,
                row: nil,
                column: nil,
                at: position,
                in: ordered
            ) ?? AnnotationAnchor.makeWholeBlock(blockID: block.id, in: ordered)

        case .paragraph(let inlines), .reference(_, let inlines):
            return sentenceAnchorInInlines(
                inlines,
                blockID: block.id,
                item: nil,
                row: nil,
                column: nil,
                at: position,
                in: ordered
            )

        case .list(_, let items):
            let itemIdx = max(0, min(position.position.item ?? 0, max(0, items.count - 1)))
            guard items.indices.contains(itemIdx) else { return nil }
            return sentenceAnchorInInlines(
                items[itemIdx],
                blockID: block.id,
                item: itemIdx,
                row: nil,
                column: nil,
                at: position,
                in: ordered
            )

        case .table(let table):
            if let row = position.position.row {
                let grid = TableGrid(table: table)
                if let col = position.column,
                   let slot = grid.slot(atGridRow: row, column: col) {
                    if let sent = sentenceAnchorInInlines(
                        slot.cell.content,
                        blockID: block.id,
                        item: nil,
                        row: row,
                        column: col,
                        at: position,
                        in: ordered
                    ) {
                        return sent
                    }
                    return AnnotationAnchor.makeTableRegion(
                        blockID: block.id,
                        region: .singleCell(row: row, column: col),
                        in: ordered
                    )
                }
                return AnnotationAnchor.makeTableRegion(
                    blockID: block.id,
                    region: .row(row, columnCount: max(1, grid.columnCount)),
                    in: ordered
                )
            } else {
                return sentenceAnchorInInlines(
                    table.caption,
                    blockID: block.id,
                    item: nil,
                    row: nil,
                    column: nil,
                    at: position,
                    in: ordered
                )
            }
        }
    }

    /// Expands a range between two `BlockTextPosition`s to full sentence boundaries (for long-press drag or Pencil strokes).
    public static func sentenceAnchorRange(
        from rawStart: BlockTextPosition,
        to rawEnd: BlockTextPosition,
        in paper: Paper
    ) -> AnnotationAnchor? {
        guard let initial = AnnotationAnchor.make(from: rawStart, to: rawEnd, in: paper) else {
            return nil
        }
        guard let startSent = sentenceAnchor(at: initial.start, in: paper),
              let endSent = sentenceAnchor(at: initial.end, in: paper) else {
            return initial
        }
        return AnnotationAnchor.make(from: startSent.start, to: endSent.end, in: paper) ?? initial
    }

    /// Converts an `Utterance` (e.g. currently spoken sentence in `PlaybackController`) into an `AnnotationAnchor`.
    public static func anchor(
        for utterance: Utterance,
        in paper: Paper,
        expandSplitChunksToSentence: Bool = false
    ) -> AnnotationAnchor? {
        let ordered = paper.inReadingOrder()
        guard let block = ordered.blocks.first(where: { $0.id == utterance.blockID }) else {
            return nil
        }

        // Table row utterance: start == end == TextPosition(row: r, inline: 0, offset: 0)
        if case .table(let table) = block.kind, let row = utterance.start?.row {
            let grid = TableGrid(table: table)
            return AnnotationAnchor.makeTableRegion(
                blockID: block.id,
                region: .row(row, columnCount: max(1, grid.columnCount)),
                in: ordered
            )
        }

        guard let start = utterance.start, let end = utterance.end else {
            return AnnotationAnchor.makeWholeBlock(blockID: block.id, in: ordered)
        }

        let startPos = BlockTextPosition(blockID: block.id, position: start)
        let endPos = BlockTextPosition(blockID: block.id, position: end)

        if expandSplitChunksToSentence {
            if let expanded = sentenceAnchorRange(from: startPos, to: endPos, in: ordered) {
                return expanded
            }
        }

        return AnnotationAnchor.make(from: startPos, to: endPos, in: ordered)
    }

    // MARK: - Helpers

    private static func sentenceAnchorInInlines(
        _ inlines: [Inline],
        blockID: String,
        item: Int?,
        row: Int?,
        column: Int?,
        at position: BlockTextPosition,
        in orderedPaper: Paper
    ) -> AnnotationAnchor? {
        let map = InlineIndexMap(inlines: inlines)
        guard map.totalCharCount > 0 else { return nil }

        let sentences = splitSentences(in: map)
        guard !sentences.isEmpty else { return nil }

        let targetCharOffset = map.charOffset(for: position.position)
        let chosenRange: Range<Int>

        if let exact = sentences.first(where: { targetCharOffset >= $0.lowerBound && targetCharOffset <= $0.upperBound }) {
            chosenRange = exact
        } else if let next = sentences.first(where: { $0.lowerBound > targetCharOffset }) {
            chosenRange = next
        } else {
            chosenRange = sentences.last!
        }

        guard let posRange = map.textPositionRange(for: chosenRange, item: item, row: row) else {
            return nil
        }
        let s = BlockTextPosition(blockID: blockID, position: posRange.start, column: column)
        let e = BlockTextPosition(blockID: blockID, position: posRange.end, column: column)
        return AnnotationAnchor.make(from: s, to: e, in: orderedPaper)
    }

    // MARK: - SpeechScript SentenceSplitter Parity

    private struct InlineSpan {
        let index: Int
        let inline: Inline
        let charStart: Int
        let charEnd: Int
        var charCount: Int { charEnd - charStart }
    }

    private struct InlineIndexMap {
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

        func charOffset(for position: TextPosition) -> Int {
            guard !spans.isEmpty else { return 0 }
            let idx = max(0, min(position.inline, spans.count - 1))
            let span = spans[idx]
            let clamped = max(0, min(position.offset, span.charCount))
            return span.charStart + clamped
        }

        func trimmedRange(_ range: Range<Int>) -> Range<Int>? {
            var lo = max(0, range.lowerBound)
            var hi = min(chars.count, range.upperBound)
            while lo < hi && chars[lo].isWhitespace { lo += 1 }
            while hi > lo && chars[hi - 1].isWhitespace { hi -= 1 }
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
    }

    private static let alwaysContinueAbbreviations: Set<String> = [
        "e.g.", "i.e.", "et al.",
        "fig.", "figs.", "eq.", "eqs.", "sec.", "secs.", "tab.", "tabs.",
        "ref.", "refs.", "vol.", "no.", "ch.", "app.", "alg.", "def.",
        "thm.", "prop.", "lem.", "cor.", "vs.", "approx.", "cf.",
        "dr.", "prof.", "mr.", "ms.", "mrs.", "st.", "inc.", "ltd.", "co."
    ]

    private static let conditionalAbbreviations: Set<String> = ["resp.", "etc."]

    private static let nonInitialPrecedingWords: Set<String> = [
        "section", "appendix", "table", "figure", "part", "phase",
        "step", "class", "type", "group", "model", "algorithm",
        "theorem", "lemma", "corollary", "proposition", "definition",
        "case", "option", "experiment", "task"
    ]

    private static func splitSentences(in map: InlineIndexMap) -> [Range<Int>] {
        let text = map.fullDisplayText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text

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
        for span in map.spans where span.charCount > 0 {
            if case .text = span.inline { continue }
            if prev.upperBound > span.charStart && next.lowerBound < span.charEnd {
                return true
            }
        }

        let left = map.text(in: prev)
        let right = map.text(in: next)
        guard !left.isEmpty, !right.isEmpty else { return true }

        if let first = right.first, ".,;:!?)]}".contains(first) { return true }
        if let last = left.last, "([".contains(last) { return true }

        let leftLower = left.lowercased()
        for abbr in alwaysContinueAbbreviations {
            if leftLower.hasSuffix(abbr) && hasWordBoundaryBeforeSuffix(leftLower, suffix: abbr) {
                return true
            }
        }

        for abbr in conditionalAbbreviations {
            if leftLower.hasSuffix(abbr) && hasWordBoundaryBeforeSuffix(leftLower, suffix: abbr) {
                if let rFirst = right.first, !rFirst.isUppercase {
                    return true
                }
            }
        }

        if left.hasSuffix("."), left.count >= 2,
           let beforeDot = left.dropLast().last, beforeDot.isNumber,
           let rightFirst = right.first, rightFirst.isNumber {
            return true
        }

        if left.hasSuffix("."), left.count >= 2 {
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
}
