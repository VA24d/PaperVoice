import Foundation
import PaperModel
import SpeechScript

/// Options controlling in-paper search matching.
public struct PaperSearchOptions: Sendable, Equatable {
    public var wholeWord: Bool
    public var caseSensitive: Bool
    public var diacriticSensitive: Bool
    public var includeReferences: Bool
    public var expandAbbreviations: Bool

    public init(
        wholeWord: Bool = false,
        caseSensitive: Bool = false,
        diacriticSensitive: Bool = false,
        includeReferences: Bool = true,
        expandAbbreviations: Bool = true
    ) {
        self.wholeWord = wholeWord
        self.caseSensitive = caseSensitive
        self.diacriticSensitive = diacriticSensitive
        self.includeReferences = includeReferences
        self.expandAbbreviations = expandAbbreviations
    }
}

/// One in-paper search hit with exact reading-order anchor and contextual snippet.
public struct PaperSearchResult: Sendable, Identifiable, Equatable {
    public enum MatchSource: Sendable, Equatable {
        case heading
        case prose
        case listItem(Int)
        case tableCell(row: Int, column: Int)
        case caption
        case footnote(id: String, mark: String)
        case equationLatex
        case equationSpoken
        case inlineMathLatex
        case inlineMathSpoken
        case code
        case reference
    }

    public let id: String
    public let blockID: String
    public let sectionTitle: String?
    public let snippet: String
    /// Character offset range of the highlighted match inside `snippet`.
    public let snippetMatchRange: Range<Int>
    public let anchor: AnnotationAnchor
    public let source: MatchSource
    public let matchedViaAbbreviation: Bool
    public let pageIndex: Int?
}

/// Fast in-memory search index for a single `Paper` in reading order (`paper.inReadingOrder()`).
public struct PaperSearchIndex: Sendable {
    private struct IndexedInlineSpan: Sendable {
        let inlineIndex: Int
        let charStart: Int
        let charEnd: Int
        let isMath: Bool
        let latex: String?
    }

    private struct IndexedEntry: Sendable {
        let blockID: String
        let blockIndex: Int
        let sectionTitle: String?
        let pageIndex: Int?
        let source: PaperSearchResult.MatchSource
        let item: Int?
        let row: Int?
        let column: Int?
        let displayText: String
        let inlineSpans: [IndexedInlineSpan]
        let auxiliaryTexts: [(text: String, source: PaperSearchResult.MatchSource, inlineIndex: Int?)]
        let isWholeBlock: Bool
    }

    private let orderedPaper: Paper
    private let entries: [IndexedEntry]
    private let abbreviationDefinitions: [String: String]

    public init(paper: Paper) {
        let ordered = paper.inReadingOrder()
        self.orderedPaper = ordered
        self.abbreviationDefinitions = AbbreviationExpander.collect(from: ordered).definitions

        var builtEntries: [IndexedEntry] = []
        var currentSection: String?
        var firstReferencingBlockByFootnoteID: [String: (blockID: String, blockIndex: Int, pageIndex: Int?, sectionTitle: String?)] = [:]

        func recordFootnoteRefs(in inlines: [Inline], block: Block, blockIndex: Int, section: String?) {
            for inline in inlines {
                if case .footnoteRef(let fnID, _) = inline,
                   firstReferencingBlockByFootnoteID[fnID] == nil {
                    firstReferencingBlockByFootnoteID[fnID] = (block.id, blockIndex, block.pageIndex, section)
                }
            }
        }

        func makeInlineEntry(
            inlines: [Inline],
            block: Block,
            blockIndex: Int,
            section: String?,
            source: PaperSearchResult.MatchSource,
            item: Int? = nil,
            row: Int? = nil,
            column: Int? = nil
        ) -> IndexedEntry? {
            var display = ""
            var spans: [IndexedInlineSpan] = []
            var aux: [(text: String, source: PaperSearchResult.MatchSource, inlineIndex: Int?)] = []
            var cursor = 0

            for (idx, inline) in inlines.enumerated() {
                let d = inline.displayText
                let count = d.count
                var isMath = false
                var latexStr: String?

                if case .math(let latex, _) = inline {
                    isMath = true
                    latexStr = latex
                    if let latex = latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
                        aux.append((latex, .inlineMathLatex, idx))
                        let spoken = LatexSpeech.verbalize(latex)
                        if !spoken.isEmpty {
                            aux.append((spoken, .inlineMathSpoken, idx))
                        }
                    }
                }

                spans.append(IndexedInlineSpan(
                    inlineIndex: idx,
                    charStart: cursor,
                    charEnd: cursor + count,
                    isMath: isMath,
                    latex: latexStr
                ))
                display += d
                cursor += count
            }

            guard !display.isEmpty || !aux.isEmpty else { return nil }
            return IndexedEntry(
                blockID: block.id,
                blockIndex: blockIndex,
                sectionTitle: section,
                pageIndex: block.pageIndex,
                source: source,
                item: item,
                row: row,
                column: column,
                displayText: display,
                inlineSpans: spans,
                auxiliaryTexts: aux,
                isWholeBlock: false
            )
        }

        for (bIdx, block) in ordered.blocks.enumerated() {
            switch block.kind {
            case .heading(_, let number, let text):
                let title = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                if !title.isEmpty {
                    currentSection = title
                    builtEntries.append(IndexedEntry(
                        blockID: block.id,
                        blockIndex: bIdx,
                        sectionTitle: currentSection,
                        pageIndex: block.pageIndex,
                        source: .heading,
                        item: nil,
                        row: nil,
                        column: nil,
                        displayText: title,
                        inlineSpans: [IndexedInlineSpan(inlineIndex: 0, charStart: 0, charEnd: title.count, isMath: false, latex: nil)],
                        auxiliaryTexts: [],
                        isWholeBlock: false
                    ))
                }

            case .paragraph(let inlines):
                recordFootnoteRefs(in: inlines, block: block, blockIndex: bIdx, section: currentSection)
                if let entry = makeInlineEntry(inlines: inlines, block: block, blockIndex: bIdx, section: currentSection, source: .prose) {
                    builtEntries.append(entry)
                }

            case .list(_, let items):
                for (itemIdx, itemInlines) in items.enumerated() {
                    recordFootnoteRefs(in: itemInlines, block: block, blockIndex: bIdx, section: currentSection)
                    if let entry = makeInlineEntry(inlines: itemInlines, block: block, blockIndex: bIdx, section: currentSection, source: .listItem(itemIdx), item: itemIdx) {
                        builtEntries.append(entry)
                    }
                }

            case .equation(let eq):
                let display = PaperTextMap.equationAnchorText(eq)
                var aux: [(text: String, source: PaperSearchResult.MatchSource, inlineIndex: Int?)] = []
                if let latex = eq.latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
                    aux.append((latex, .equationLatex, nil))
                    let spoken = LatexSpeech.verbalize(latex)
                    if !spoken.isEmpty {
                        aux.append((spoken, .equationSpoken, nil))
                    }
                }
                if let raw = eq.rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, raw != display {
                    aux.append((raw, .equationLatex, nil))
                    let spokenRaw = LatexSpeech.verbalize(raw)
                    if !spokenRaw.isEmpty {
                        aux.append((spokenRaw, .equationSpoken, nil))
                    }
                }
                builtEntries.append(IndexedEntry(
                    blockID: block.id,
                    blockIndex: bIdx,
                    sectionTitle: currentSection,
                    pageIndex: block.pageIndex,
                    source: .equationLatex,
                    item: nil,
                    row: nil,
                    column: nil,
                    displayText: display,
                    inlineSpans: [IndexedInlineSpan(inlineIndex: 0, charStart: 0, charEnd: display.count, isMath: true, latex: eq.latex)],
                    auxiliaryTexts: aux,
                    isWholeBlock: true
                ))

            case .table(let table):
                if !table.caption.isEmpty {
                    recordFootnoteRefs(in: table.caption, block: block, blockIndex: bIdx, section: currentSection)
                    if let capEntry = makeInlineEntry(inlines: table.caption, block: block, blockIndex: bIdx, section: currentSection, source: .caption) {
                        builtEntries.append(capEntry)
                    }
                }
                let grid = TableGrid(table: table)
                for slot in grid.slots {
                    recordFootnoteRefs(in: slot.cell.content, block: block, blockIndex: bIdx, section: currentSection)
                    if let cellEntry = makeInlineEntry(
                        inlines: slot.cell.content,
                        block: block,
                        blockIndex: bIdx,
                        section: currentSection,
                        source: .tableCell(row: slot.gridRow, column: slot.gridColumn),
                        item: nil,
                        row: slot.gridRow,
                        column: slot.gridColumn
                    ) {
                        builtEntries.append(cellEntry)
                    }
                }
                for note in table.notes {
                    if let noteEntry = makeInlineEntry(inlines: note, block: block, blockIndex: bIdx, section: currentSection, source: .caption) {
                        builtEntries.append(noteEntry)
                    }
                }

            case .figure(let fig):
                if !fig.caption.isEmpty {
                    recordFootnoteRefs(in: fig.caption, block: block, blockIndex: bIdx, section: currentSection)
                    if let capEntry = makeInlineEntry(inlines: fig.caption, block: block, blockIndex: bIdx, section: currentSection, source: .caption) {
                        builtEntries.append(capEntry)
                    }
                }

            case .code(let caption, let text):
                if let caption, !caption.isEmpty,
                   let capEntry = makeInlineEntry(inlines: caption, block: block, blockIndex: bIdx, section: currentSection, source: .caption) {
                    builtEntries.append(capEntry)
                }
                if !text.isEmpty {
                    builtEntries.append(IndexedEntry(
                        blockID: block.id,
                        blockIndex: bIdx,
                        sectionTitle: currentSection,
                        pageIndex: block.pageIndex,
                        source: .code,
                        item: nil,
                        row: nil,
                        column: nil,
                        displayText: text,
                        inlineSpans: [IndexedInlineSpan(inlineIndex: 0, charStart: 0, charEnd: text.count, isMath: false, latex: nil)],
                        auxiliaryTexts: [],
                        isWholeBlock: true
                    ))
                }

            case .reference(let label, let content):
                var fullInlines = content
                if let label, !label.isEmpty {
                    fullInlines = [.text(label + " ")] + content
                }
                if let entry = makeInlineEntry(inlines: fullInlines, block: block, blockIndex: bIdx, section: currentSection, source: .reference) {
                    builtEntries.append(entry)
                }
            }
        }

        // Index footnotes (attached to the first block that references them, or fallback block)
        for fn in ordered.footnotes {
            let refInfo = firstReferencingBlockByFootnoteID[fn.id]
            let targetBlockID = refInfo?.blockID ?? ordered.blocks.first?.id ?? "footnote-\(fn.id)"
            let targetBlockIdx = refInfo?.blockIndex ?? ordered.blocks.count
            let fnText = fn.content.displayText
            guard !fnText.isEmpty else { continue }
            builtEntries.append(IndexedEntry(
                blockID: targetBlockID,
                blockIndex: targetBlockIdx,
                sectionTitle: refInfo?.sectionTitle ?? "Footnotes",
                pageIndex: refInfo?.pageIndex,
                source: .footnote(id: fn.id, mark: fn.mark),
                item: nil,
                row: nil,
                column: nil,
                displayText: fnText,
                inlineSpans: [IndexedInlineSpan(inlineIndex: 0, charStart: 0, charEnd: fnText.count, isMath: false, latex: nil)],
                auxiliaryTexts: [],
                isWholeBlock: true
            ))
        }

        self.entries = builtEntries
    }

    // MARK: - Search Execution

    public func search(_ rawQuery: String, options: PaperSearchOptions = PaperSearchOptions()) -> [PaperSearchResult] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let variants = buildQueryVariants(for: trimmed, options: options)
        var results: [PaperSearchResult] = []
        var seenDedupKeys: Set<String> = []
        var resultCounter = 0

        for entry in entries {
            if !options.includeReferences, case .reference = entry.source {
                continue
            }

            // 1. Search main displayText across query variants
            for variant in variants {
                let effectiveWholeWord = options.wholeWord || variant.forceWholeWord
                let matches = findMatches(
                    of: variant.text,
                    in: entry.displayText,
                    caseSensitive: variant.forceCaseSensitive || options.caseSensitive,
                    diacriticSensitive: options.diacriticSensitive,
                    wholeWord: effectiveWholeWord
                )
                for charRange in matches {
                    guard let anchor = buildAnchor(for: entry, charRange: charRange) else { continue }
                    let dedupKey = "\(entry.blockID)|\(entry.item ?? -1)|\(entry.row ?? -1)|\(entry.column ?? -1)|\(charRange.lowerBound)-\(charRange.upperBound)|\(sourceKey(entry.source))"
                    guard seenDedupKeys.insert(dedupKey).inserted else { continue }

                    let (snippet, snippetRange) = makeSnippet(in: entry.displayText, matchRange: charRange)
                    resultCounter += 1
                    results.append(PaperSearchResult(
                        id: "sr-\(resultCounter)",
                        blockID: entry.blockID,
                        sectionTitle: entry.sectionTitle,
                        snippet: snippet,
                        snippetMatchRange: snippetRange,
                        anchor: anchor,
                        source: entry.source,
                        matchedViaAbbreviation: variant.isAbbreviationExpansion,
                        pageIndex: entry.pageIndex
                    ))
                }
            }

            // 2. Search auxiliary forms (equation LaTeX, spoken math, inline math LaTeX/spoken)
            for aux in entry.auxiliaryTexts {
                for variant in variants {
                    let effectiveWholeWord = options.wholeWord || variant.forceWholeWord
                    let matches = findMatches(
                        of: variant.text,
                        in: aux.text,
                        caseSensitive: variant.forceCaseSensitive || options.caseSensitive,
                        diacriticSensitive: options.diacriticSensitive,
                        wholeWord: effectiveWholeWord
                    )
                    for charRange in matches {
                        guard let anchor = buildAuxAnchor(for: entry, inlineIndex: aux.inlineIndex) else { continue }
                        let dedupKey = "\(entry.blockID)|\(entry.item ?? -1)|\(entry.row ?? -1)|\(entry.column ?? -1)|aux-\(aux.inlineIndex ?? -1)|\(sourceKey(aux.source))"
                        guard seenDedupKeys.insert(dedupKey).inserted else { continue }

                        let (snippet, snippetRange) = makeSnippet(in: aux.text, matchRange: charRange)
                        resultCounter += 1
                        results.append(PaperSearchResult(
                            id: "sr-\(resultCounter)",
                            blockID: entry.blockID,
                            sectionTitle: entry.sectionTitle,
                            snippet: snippet,
                            snippetMatchRange: snippetRange,
                            anchor: anchor,
                            source: aux.source,
                            matchedViaAbbreviation: variant.isAbbreviationExpansion,
                            pageIndex: entry.pageIndex
                        ))
                    }
                }
            }
        }

        return results
    }

    // MARK: - Query Variants (Abbreviation Expansion)

    private struct QueryVariant {
        let text: String
        let isAbbreviationExpansion: Bool
        let forceWholeWord: Bool
        let forceCaseSensitive: Bool
    }

    private func buildQueryVariants(for query: String, options: PaperSearchOptions) -> [QueryVariant] {
        var variants: [QueryVariant] = [
            QueryVariant(text: query, isAbbreviationExpansion: false, forceWholeWord: false, forceCaseSensitive: false)
        ]

        guard options.expandAbbreviations, !abbreviationDefinitions.isEmpty else {
            return variants
        }

        let normQuery = normalizeForAbbrevMatch(query)
        var seen: Set<String> = [query.lowercased()]

        for (short, long) in abbreviationDefinitions {
            let normLong = normalizeForAbbrevMatch(long)
            let normShort = short.lowercased()

            // Long form in query -> also search short form (e.g. "supervised fine-tuning" -> "SFT")
            if !normLong.isEmpty && containsWholePhrase(normQuery, phrase: normLong) {
                let replaced = replaceWholePhrase(in: normQuery, phrase: normLong, with: short)
                if seen.insert(replaced.lowercased()).inserted {
                    variants.append(QueryVariant(
                        text: replaced,
                        isAbbreviationExpansion: true,
                        forceWholeWord: true,
                        forceCaseSensitive: false
                    ))
                }
                let pluralReplaced = replaceWholePhrase(in: normQuery, phrase: normLong, with: short + "s")
                if seen.insert(pluralReplaced.lowercased()).inserted {
                    variants.append(QueryVariant(
                        text: pluralReplaced,
                        isAbbreviationExpansion: true,
                        forceWholeWord: true,
                        forceCaseSensitive: false
                    ))
                }
            }

            // Short form in query -> also search long form (e.g. "SFT" -> "supervised fine-tuning")
            if !normShort.isEmpty && containsWholePhrase(normQuery, phrase: normShort) {
                let replaced = replaceWholePhrase(in: normQuery, phrase: normShort, with: long)
                if seen.insert(replaced.lowercased()).inserted {
                    variants.append(QueryVariant(
                        text: replaced,
                        isAbbreviationExpansion: true,
                        forceWholeWord: options.wholeWord,
                        forceCaseSensitive: false
                    ))
                }
            }
        }

        return variants
    }

    private func normalizeForAbbrevMatch(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func containsWholePhrase(_ haystack: String, phrase: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        let pattern = #"(?<![A-Za-z0-9])"# + escaped + #"(?![A-Za-z0-9])"#
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }

    private func replaceWholePhrase(in haystack: String, phrase: String, with replacement: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        let pattern = #"(?<![A-Za-z0-9])"# + escaped + #"(?![A-Za-z0-9])"#
        return haystack.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    // MARK: - Character-Mapped Folding Search

    private func findMatches(
        of query: String,
        in source: String,
        caseSensitive: Bool,
        diacriticSensitive: Bool,
        wholeWord: Bool
    ) -> [Range<Int>] {
        guard !query.isEmpty, !source.isEmpty else { return [] }

        var foldOptions: String.CompareOptions = []
        if !caseSensitive { foldOptions.insert(.caseInsensitive) }
        if !diacriticSensitive { foldOptions.insert(.diacriticInsensitive) }

        let foldedQuery = foldOptions.isEmpty
            ? query
            : query.folding(options: foldOptions, locale: .current)
        let normalizedQuery = collapseSearchWhitespace(foldedQuery)
        guard !normalizedQuery.isEmpty else { return [] }

        let origChars = Array(source)
        var foldedChars: [Character] = []
        var origIndexForFolded: [Int] = []
        foldedChars.reserveCapacity(origChars.count)
        origIndexForFolded.reserveCapacity(origChars.count)

        var lastWasSpace = false
        for (i, ch) in origChars.enumerated() {
            if ch.isWhitespace || ch.isNewline {
                if !lastWasSpace && !foldedChars.isEmpty {
                    foldedChars.append(" ")
                    origIndexForFolded.append(i)
                    lastWasSpace = true
                }
            } else {
                let piece = foldOptions.isEmpty
                    ? String(ch)
                    : String(ch).folding(options: foldOptions, locale: .current)
                for fch in piece {
                    foldedChars.append(fch)
                    origIndexForFolded.append(i)
                }
                lastWasSpace = false
            }
        }
        if foldedChars.last == " " {
            foldedChars.removeLast()
            origIndexForFolded.removeLast()
        }

        let hayStr = String(foldedChars)
        guard !hayStr.isEmpty else { return [] }

        var results: [Range<Int>] = []
        var searchStart = hayStr.startIndex
        while searchStart < hayStr.endIndex,
              let found = hayStr.range(of: normalizedQuery, options: [], range: searchStart..<hayStr.endIndex) {
            let fLo = hayStr.distance(from: hayStr.startIndex, to: found.lowerBound)
            let fHi = hayStr.distance(from: hayStr.startIndex, to: found.upperBound)

            let origLo = origIndexForFolded[fLo]
            let origHi: Int
            if fHi < origIndexForFolded.count {
                origHi = origIndexForFolded[fHi]
            } else {
                origHi = origChars.count
            }
            // Trim any trailing whitespace included because of collapsed space
            var trimmedHi = origHi
            while trimmedHi > origLo && origChars[trimmedHi - 1].isWhitespace {
                trimmedHi -= 1
            }

            if trimmedHi > origLo {
                if !wholeWord || isWholeWordMatch(chars: origChars, range: origLo..<trimmedHi) {
                    results.append(origLo..<trimmedHi)
                }
            }
            searchStart = found.upperBound
        }
        return results
    }

    private func collapseSearchWhitespace(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func isWholeWordMatch(chars: [Character], range: Range<Int>) -> Bool {
        let beforeOK: Bool
        if range.lowerBound == 0 {
            beforeOK = true
        } else {
            let prev = chars[range.lowerBound - 1]
            beforeOK = !prev.isLetter && !prev.isNumber
        }
        let afterOK: Bool
        if range.upperBound >= chars.count {
            afterOK = true
        } else {
            let next = chars[range.upperBound]
            afterOK = !next.isLetter && !next.isNumber
        }
        return beforeOK && afterOK
    }

    // MARK: - Anchor & Snippet Builders

    private func buildAnchor(for entry: IndexedEntry, charRange: Range<Int>) -> AnnotationAnchor? {
        if entry.isWholeBlock {
            if case .footnote = entry.source {
                return AnnotationAnchor(
                    start: BlockTextPosition(blockID: entry.blockID, inline: 0, offset: 0),
                    end: BlockTextPosition(blockID: entry.blockID, inline: 0, offset: 0),
                    wholeBlock: true,
                    textQuote: TextQuoteSelector(exact: String(Array(entry.displayText)[charRange])),
                    sectionHint: entry.sectionTitle
                )
            }
            return AnnotationAnchor.makeWholeBlock(blockID: entry.blockID, in: orderedPaper)
        }

        guard let startSpan = entry.inlineSpans.first(where: { charRange.lowerBound >= $0.charStart && charRange.lowerBound < $0.charEnd }),
              let endSpan = entry.inlineSpans.last(where: { charRange.upperBound > $0.charStart && charRange.upperBound <= $0.charEnd }) else {
            return AnnotationAnchor.makeWholeBlock(blockID: entry.blockID, in: orderedPaper)
        }

        let startOffset = startSpan.isMath ? 0 : (charRange.lowerBound - startSpan.charStart)
        let endOffset = endSpan.isMath ? (endSpan.charEnd - endSpan.charStart) : (charRange.upperBound - endSpan.charStart)

        let startPos = BlockTextPosition(
            blockID: entry.blockID,
            item: entry.item,
            row: entry.row,
            column: entry.column,
            inline: startSpan.inlineIndex,
            offset: startOffset
        )
        let endPos = BlockTextPosition(
            blockID: entry.blockID,
            item: entry.item,
            row: entry.row,
            column: entry.column,
            inline: endSpan.inlineIndex,
            offset: endOffset
        )

        if let built = AnnotationAnchor.make(from: startPos, to: endPos, in: orderedPaper) {
            return built
        }

        // Reference or synthetic footnote fallback
        let chars = Array(entry.displayText)
        let exact = String(chars[charRange])
        return AnnotationAnchor(
            start: startPos,
            end: endPos,
            wholeBlock: false,
            textQuote: TextQuoteSelector(exact: exact),
            sectionHint: entry.sectionTitle
        )
    }

    private func buildAuxAnchor(for entry: IndexedEntry, inlineIndex: Int?) -> AnnotationAnchor? {
        if let inlineIndex,
           let span = entry.inlineSpans.first(where: { $0.inlineIndex == inlineIndex }) {
            let startPos = BlockTextPosition(
                blockID: entry.blockID,
                item: entry.item,
                row: entry.row,
                column: entry.column,
                inline: span.inlineIndex,
                offset: 0
            )
            let endPos = BlockTextPosition(
                blockID: entry.blockID,
                item: entry.item,
                row: entry.row,
                column: entry.column,
                inline: span.inlineIndex,
                offset: span.charEnd - span.charStart
            )
            if let anchor = AnnotationAnchor.make(from: startPos, to: endPos, in: orderedPaper) {
                return anchor
            }
        }
        return AnnotationAnchor.makeWholeBlock(blockID: entry.blockID, in: orderedPaper)
    }

    private func makeSnippet(in text: String, matchRange: Range<Int>, contextChars: Int = 42) -> (String, Range<Int>) {
        let chars = Array(text)
        let lo = max(0, matchRange.lowerBound - contextChars)
        let hi = min(chars.count, matchRange.upperBound + contextChars)

        let prefixEllipsis = lo > 0 ? "…" : ""
        let suffixEllipsis = hi < chars.count ? "…" : ""
        let slice = String(chars[lo..<hi])
        let snippet = prefixEllipsis + slice + suffixEllipsis
        let offsetShift = prefixEllipsis.count - lo
        let rangeInSnippet = (matchRange.lowerBound + offsetShift)..<(matchRange.upperBound + offsetShift)
        return (snippet, rangeInSnippet)
    }

    private func sourceKey(_ source: PaperSearchResult.MatchSource) -> String {
        switch source {
        case .heading: "h"
        case .prose: "p"
        case .listItem(let i): "l:\(i)"
        case .tableCell(let r, let c): "t:\(r):\(c)"
        case .caption: "cap"
        case .footnote(let id, _): "fn:\(id)"
        case .equationLatex: "eql"
        case .equationSpoken: "eqs"
        case .inlineMathLatex: "iml"
        case .inlineMathSpoken: "ims"
        case .code: "code"
        case .reference: "ref"
        }
    }
}
