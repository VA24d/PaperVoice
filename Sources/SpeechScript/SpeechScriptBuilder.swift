import Foundation
import PaperModel

/// Converts a structured `Paper` into an ordered list of speakable `Utterance`s
/// with exact reader highlight coordinates (`TextPosition`).
public struct SpeechScriptBuilder: Sendable {
    public let settings: SpeechSettings
    public let verbalizer: (any MathVerbalizer)?
    public let tableSummarizer: (any TableSummarizer)?

    public init(
        settings: SpeechSettings,
        verbalizer: (any MathVerbalizer)? = nil,
        tableSummarizer: (any TableSummarizer)? = nil
    ) {
        self.settings = settings
        self.verbalizer = verbalizer
        self.tableSummarizer = tableSummarizer
    }

    public func build(paper: Paper) async -> [Utterance] {
        var builder = ScriptAccumulator(
            settings: settings,
            verbalizer: verbalizer,
            tableSummarizer: tableSummarizer,
            // Same order as the reader: floats follow the paragraph that first mentions them.
            paper: paper.inReadingOrder()
        )
        return await builder.build()
    }

    /// Returns prose from the nearest preceding and following blocks around `index` for AI context.
    /// `index` refers to `paper.blocks`; pass a paper already in reading order (`inReadingOrder()`)
    /// so the context matches what `build(paper:)` uses.
    public static func surroundingContext(forBlockAt index: Int, in paper: Paper) -> String {
        guard paper.blocks.indices.contains(index) else { return "" }

        var before = ""
        if index > 0 {
            for i in stride(from: index - 1, through: max(0, index - 4), by: -1) {
                let text = blockSummaryText(paper.blocks[i])
                if !text.isEmpty {
                    before = text
                    break
                }
            }
        }

        var after = ""
        if index + 1 < paper.blocks.count {
            for i in (index + 1)...min(paper.blocks.count - 1, index + 4) {
                if case .heading = paper.blocks[i].kind {
                    break
                }
                let text = blockSummaryText(paper.blocks[i])
                if !text.isEmpty {
                    after = text
                    break
                }
            }
        }

        return [before, after].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func blockSummaryText(_ block: Block) -> String {
        switch block.kind {
        case .paragraph(let inlines): return inlines.displayText
        case .heading(_, let num, let text): return [num, text].compactMap { $0 }.joined(separator: " ")
        case .list(_, let items): return items.first?.displayText ?? ""
        default: return ""
        }
    }
}

// MARK: - Internal Builder State

private struct ScriptAccumulator {
    let settings: SpeechSettings
    let verbalizer: (any MathVerbalizer)?
    let tableSummarizer: (any TableSummarizer)?
    let paper: Paper
    let footnotesByID: [String: Footnote]
    let abbreviations: AbbreviationExpander?
    var emittedFootnoteIDs: Set<String> = []
    var utterances: [Utterance] = []

    init(
        settings: SpeechSettings,
        verbalizer: (any MathVerbalizer)?,
        tableSummarizer: (any TableSummarizer)?,
        paper: Paper
    ) {
        self.settings = settings
        self.verbalizer = verbalizer
        self.tableSummarizer = tableSummarizer
        self.paper = paper
        self.abbreviations = settings.expandAbbreviations ? AbbreviationExpander.collect(from: paper) : nil
        var fnMap: [String: Footnote] = [:]
        for fn in paper.footnotes {
            fnMap[fn.id] = fn
        }
        self.footnotesByID = fnMap
    }

    mutating func build() async -> [Utterance] {
        emitFrontMatter()

        for (blockIdx, block) in paper.blocks.enumerated() {
            guard shouldInclude(block: block) else { continue }

            switch block.kind {
            case .heading(let level, let number, let text):
                emitHeading(blockID: block.id, role: block.role, level: level, number: number, text: text)

            case .paragraph(let inlines):
                emitInlines(inlines, blockID: block.id, kind: .body, itemIndex: nil, endPause: 0.35)

            case .list(let ordered, let items):
                emitList(ordered: ordered, items: items, blockID: block.id)

            case .equation(let equation):
                let context = SpeechScriptBuilder.surroundingContext(forBlockAt: blockIdx, in: paper)
                await emitEquation(equation, blockID: block.id, context: context)

            case .table(let table):
                let context = SpeechScriptBuilder.surroundingContext(forBlockAt: blockIdx, in: paper)
                await emitTable(table, blockID: block.id, context: context)

            case .figure(let figure):
                emitFigure(figure, blockID: block.id)

            case .code(let caption, let text):
                emitCode(caption: caption, text: text, blockID: block.id)

            case .reference(let label, let content):
                emitReference(label: label, content: content, blockID: block.id)
            }
        }

        // Guarantee sequential 0-based IDs
        for idx in utterances.indices {
            utterances[idx].id = idx
        }
        return utterances
    }

    // MARK: - Role Filtering

    private func shouldInclude(block: Block) -> Bool {
        switch block.role {
        case .front:
            return false // handled briefly at the top via title + authors
        case .references:
            return settings.readReferences
        case .appendix:
            return settings.readAppendix
        case .acknowledgements:
            return settings.readAcknowledgements
        case .abstract, .body:
            if case .reference = block.kind {
                return settings.readReferences
            }
            return true
        }
    }

    // MARK: - Front Matter

    private mutating func emitFrontMatter() {
        let frontBlockID = paper.blocks.first(where: { $0.role == .front })?.id ?? "front"

        let cleanTitle = TextNormalizer.normalize(paper.title)
        if !cleanTitle.isEmpty {
            let chunks = splitPlainText(ensureTerminalPunctuation(cleanTitle), maxLength: SentenceSplitter.maxSpokenCharacters)
            for (i, chunk) in chunks.enumerated() {
                appendUtterance(
                    blockID: frontBlockID,
                    kind: .heading,
                    spokenText: chunk,
                    pauseAfter: i == chunks.count - 1 ? 0.45 : 0.15
                )
            }
        }

        let cleanedAuthors = paper.authors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if !cleanedAuthors.isEmpty {
            let authorLine: String
            switch cleanedAuthors.count {
            case 1:
                authorLine = "By \(cleanedAuthors[0])."
            case 2:
                authorLine = "By \(cleanedAuthors[0]) and \(cleanedAuthors[1])."
            case 3:
                authorLine = "By \(cleanedAuthors[0]), \(cleanedAuthors[1]), and \(cleanedAuthors[2])."
            default:
                authorLine = "By \(cleanedAuthors[0]) and colleagues."
            }
            let normalizedAuthors = TextNormalizer.normalize(authorLine)
            if !normalizedAuthors.isEmpty {
                appendUtterance(
                    blockID: frontBlockID,
                    kind: .body,
                    spokenText: normalizedAuthors,
                    pauseAfter: 0.4
                )
            }
        }
    }

    // MARK: - Headings

    private mutating func emitHeading(blockID: String, role: BlockRole, level: Int, number: String?, text: String) {
        let normalizedText = TextNormalizer.normalize(abbreviations?.apply(text) ?? text)
        let cleanNumber = number?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))

        let spoken: String
        if let cleanNumber, !cleanNumber.isEmpty {
            let lowerText = normalizedText.lowercased()
            let lowerNum = cleanNumber.lowercased()
            if lowerNum.hasPrefix("section") || lowerNum.hasPrefix("appendix") || lowerText.hasPrefix("section ") || lowerText.hasPrefix("appendix ") {
                spoken = normalizedText.isEmpty ? cleanNumber : "\(cleanNumber). \(normalizedText)"
            } else if role == .appendix && level == 1 {
                if lowerText == "appendix" || normalizedText.isEmpty {
                    spoken = "Appendix \(cleanNumber)"
                } else {
                    spoken = "Appendix \(cleanNumber). \(normalizedText)"
                }
            } else {
                spoken = normalizedText.isEmpty ? "Section \(cleanNumber)" : "Section \(cleanNumber). \(normalizedText)"
            }
        } else {
            spoken = normalizedText
        }

        let finalSpoken = ensureTerminalPunctuation(spoken)
        guard !finalSpoken.isEmpty else { return }

        let headingPause = level <= 1 ? 0.55 : 0.45
        let chunks = splitPlainText(finalSpoken, maxLength: SentenceSplitter.maxSpokenCharacters)
        for (i, chunk) in chunks.enumerated() {
            appendUtterance(
                blockID: blockID,
                kind: .heading,
                spokenText: chunk,
                pauseAfter: i == chunks.count - 1 ? headingPause : 0.15
            )
        }
    }

    // MARK: - Paragraphs & Lists

    private mutating func emitInlines(
        _ inlines: [Inline],
        blockID: String,
        kind: UtteranceKind,
        itemIndex: Int?,
        prefixForFirstUtterance: String? = nil,
        endPause: Double
    ) {
        let map = SentenceSplitter.InlineIndexMap(inlines: inlines)
        let sentences = SentenceSplitter.splitSentences(in: map)
        var usedPrefix = false

        for (sIdx, sentenceRange) in sentences.enumerated() {
            // The splitter measures each range by rendering it; keep those renders so the
            // emit step below does not normalize the same text a second time.
            var rendered: [Range<Int>: String] = [:]
            let subRanges = SentenceSplitter.splitIfTooLong(sentenceRange, in: map) { subRange in
                let text = self.renderSpoken(in: map, range: subRange, skipCitations: self.settings.skipCitations)
                rendered[subRange] = text
                return text
            }

            var emittedSentence = false
            for (cIdx, chunkRange) in subRanges.enumerated() {
                var spoken = rendered[chunkRange]
                    ?? renderSpoken(in: map, range: chunkRange, skipCitations: settings.skipCitations)
                guard !spoken.isEmpty else { continue }

                if !usedPrefix, let prefix = prefixForFirstUtterance, !prefix.isEmpty {
                    spoken = "\(prefix) \(spoken)"
                    usedPrefix = true
                }

                let posRange = map.textPositionRange(for: chunkRange, item: itemIndex, row: nil)
                let isLastInBlock = (sIdx == sentences.count - 1) && (cIdx == subRanges.count - 1)
                appendUtterance(
                    blockID: blockID,
                    kind: kind,
                    spokenText: spoken,
                    start: posRange?.start,
                    end: posRange?.end,
                    // Between sentences: ~0.3 s reads as a natural breath once engine padding is trimmed.
                    pauseAfter: isLastInBlock ? endPause : 0.28
                )
                emittedSentence = true
            }

            if settings.readFootnotes && emittedSentence {
                emitFootnotesReferenced(in: map, range: sentenceRange, blockID: blockID)
            }
        }
    }

    private mutating func emitList(ordered: Bool, items: [[Inline]], blockID: String) {
        for (idx, itemInlines) in items.enumerated() {
            let prefix = ordered ? "\(idx + 1)." : nil
            let isLastItem = (idx == items.count - 1)
            emitInlines(
                itemInlines,
                blockID: blockID,
                kind: .listItem,
                itemIndex: idx,
                prefixForFirstUtterance: prefix,
                endPause: isLastItem ? 0.35 : 0.25
            )
        }
    }

    private mutating func emitFootnotesReferenced(in map: SentenceSplitter.InlineIndexMap, range: Range<Int>, blockID: String) {
        for span in map.spans where span.charStart < range.upperBound && span.charEnd > range.lowerBound {
            if case .footnoteRef(let footnoteID, let mark) = span.inline {
                guard !emittedFootnoteIDs.contains(footnoteID),
                      let footnote = footnotesByID[footnoteID] else {
                    continue
                }
                emittedFootnoteIDs.insert(footnoteID)
                let fnMap = SentenceSplitter.InlineIndexMap(inlines: footnote.content)
                let bodySpoken = renderSpoken(in: fnMap, range: 0..<fnMap.totalCharCount, skipCitations: settings.skipCitations)
                guard !bodySpoken.isEmpty else { continue }

                let cleanMark = footnote.mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? mark : footnote.mark
                let full = cleanMark.isEmpty ? "Footnote: \(bodySpoken)" : "Footnote \(cleanMark): \(bodySpoken)"
                let chunks = splitPlainText(full, maxLength: SentenceSplitter.maxSpokenCharacters)
                for (i, chunk) in chunks.enumerated() {
                    appendUtterance(
                        blockID: blockID,
                        kind: .footnote,
                        spokenText: chunk,
                        pauseAfter: i == chunks.count - 1 ? 0.25 : 0.15
                    )
                }
            }
        }
    }

    // MARK: - Equations

    private mutating func emitEquation(_ eq: Equation, blockID: String, context: String) async {
        let cleanNum = eq.number?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "()[]"))
        let prefix = (cleanNum?.isEmpty == false) ? "Equation \(cleanNum!)" : "Equation"

        var bodySpoken = ""
        if let latex = eq.latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
            if settings.formulaMode == .explain,
               let verbalizer,
               let custom = await verbalizer.verbalize(latex: latex, context: context) {
                let sanitized = sanitizeAISpeech(custom, stripLeadingEquationPrefix: true)
                if !sanitized.isEmpty {
                    bodySpoken = sanitized
                }
            }
            if bodySpoken.isEmpty {
                let ruleBased = LatexSpeech.verbalize(latex)
                bodySpoken = TextNormalizer.normalize(ruleBased)
            }
        } else if let raw = eq.rawText, isReadableRawEquation(raw) {
            let cleaned = raw
                .replacingOccurrences(of: #"[\\{}\[\]]"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            bodySpoken = TextNormalizer.normalize(LatexSpeech.verbalize(cleaned))
        } else {
            // PDF-only formula (no LaTeX) whose extracted text is not reliable: point to the screen
            // instead of reading jumbled symbols.
            bodySpoken = "shown on screen"
        }

        let full = bodySpoken.isEmpty ? prefix : "\(prefix): \(bodySpoken)"
        let chunks = splitPlainText(full, maxLength: SentenceSplitter.maxSpokenCharacters)
        for (i, chunk) in chunks.enumerated() {
            appendUtterance(
                blockID: blockID,
                kind: .equation,
                spokenText: chunk,
                pauseAfter: i == chunks.count - 1 ? 0.35 : 0.15
            )
        }
    }

    private func isReadableRawEquation(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var asciiAlnum = 0
        var garbage = 0
        for scalar in trimmed.unicodeScalars {
            if scalar == "\u{FFFD}" || (scalar.value >= 0xE000 && scalar.value <= 0xF8FF) || (scalar.value < 0x20 && scalar != "\n" && scalar != "\t") {
                garbage += 1
            } else if CharacterSet.alphanumerics.contains(scalar) {
                asciiAlnum += 1
            }
        }
        guard asciiAlnum > 0, garbage == 0 else { return false }
        // Extracted text of stacked layouts (fractions, sums with limits) comes out in visual order
        // and is unreadable. Only read short single-line formulas with a relation and few prose words.
        guard !trimmed.contains("\n"), trimmed.count <= 60 else { return false }
        guard trimmed.range(of: #"[=<>≤≥≈∈→]"#, options: .regularExpression) != nil else { return false }
        let mathWords: Set<String> = ["log", "exp", "max", "min", "argmax", "argmin", "softmax", "odds", "sigmoid", "where"]
        let proseWords = trimmed.split(whereSeparator: { !$0.isLetter })
            .filter { $0.count >= 4 && !mathWords.contains($0.lowercased()) }
        return proseWords.count <= 1
    }

    private func sanitizeAISpeech(_ s: String, stripLeadingEquationPrefix: Bool = false) -> String {
        var out = s
        if stripLeadingEquationPrefix {
            out = out.replacingOccurrences(
                of: #"^(?i)equation\s*(?:\d+(?:\.\d+)*)?\s*[:.\-–—]\s*"#,
                with: "",
                options: .regularExpression
            )
        }
        for ch in ["†", "‡", "$"] {
            out = out.replacingOccurrences(of: ch, with: "")
        }
        for ch in ["\\", "{", "}", "_", "^", "|"] {
            out = out.replacingOccurrences(of: ch, with: " ")
        }
        out = out.replacingOccurrences(
            of: #"(?i)\b(?:superscript\s+)?(?:double\s+)?dagger\b"#,
            with: "",
            options: .regularExpression
        )
        out = out.replacingOccurrences(of: #"\s+([.,;:!?])"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Tables

    private mutating func emitTable(_ table: Table, blockID: String, context: String) async {
        let captionSpoken = renderInlineArray(table.caption, stripTrailingFootnoteSymbols: true)
        let labelSpoken = table.label.map { TextNormalizer.normalize($0) }?.trimmingCharacters(in: .whitespacesAndNewlines)

        let captionFull: String
        if let labelSpoken, !labelSpoken.isEmpty {
            if captionSpoken.isEmpty {
                captionFull = ensureTerminalPunctuation(labelSpoken)
            } else if captionSpoken.lowercased().hasPrefix(labelSpoken.lowercased()) {
                captionFull = captionSpoken
            } else {
                captionFull = "\(labelSpoken): \(captionSpoken)"
            }
        } else {
            if captionSpoken.isEmpty {
                captionFull = "A table."
            } else if captionSpoken.lowercased().hasPrefix("table") {
                captionFull = captionSpoken
            } else {
                captionFull = "Table: \(captionSpoken)"
            }
        }

        let captionPos: (start: TextPosition, end: TextPosition)?
        if !table.caption.isEmpty {
            let capMap = SentenceSplitter.InlineIndexMap(inlines: table.caption)
            captionPos = capMap.textPositionRange(for: 0..<capMap.totalCharCount, item: nil, row: nil)
        } else {
            captionPos = nil
        }

        var summaryUtterances: [(text: String, isSentenceEnd: Bool)] = []
        if settings.tableMode == .summary,
           let tableSummarizer,
           let rawSummary = await tableSummarizer.summarize(table: table, context: context) {
            let sanitized = sanitizeAISpeech(rawSummary)
            if !sanitized.isEmpty {
                summaryUtterances = splitIntoSentenceChunks(sanitized)
            }
        }

        let hasBodyRows = settings.tableMode == .rowByRow && !table.rows.isEmpty
        let hasFollowUp = !summaryUtterances.isEmpty || hasBodyRows
        let captionChunks = splitPlainText(captionFull, maxLength: SentenceSplitter.maxSpokenCharacters)
        for (i, chunk) in captionChunks.enumerated() {
            let isLast = i == captionChunks.count - 1
            appendUtterance(
                blockID: blockID,
                kind: .table,
                spokenText: chunk,
                start: captionPos?.start,
                end: captionPos?.end,
                pauseAfter: isLast ? (hasFollowUp ? 0.25 : 0.35) : 0.15
            )
        }

        if settings.tableMode == .summary, !summaryUtterances.isEmpty {
            for (i, item) in summaryUtterances.enumerated() {
                let isLast = i == summaryUtterances.count - 1
                let pause = isLast ? 0.35 : (item.isSentenceEnd ? 0.28 : 0.15)
                appendUtterance(
                    blockID: blockID,
                    kind: .table,
                    spokenText: item.text,
                    start: nil,
                    end: nil,
                    pauseAfter: pause
                )
            }
            return
        }

        guard settings.tableMode == .rowByRow, !table.rows.isEmpty else { return }

        let headerCount: Int
        if table.headerRowCount > 0 {
            headerCount = min(table.headerRowCount, table.rows.count)
        } else if table.rows[0].allSatisfy(\.isHeader) {
            headerCount = 1
        } else {
            headerCount = 0
        }

        let columnHeaders = buildColumnHeaders(rows: Array(table.rows.prefix(headerCount)))

        // Track rowSpans across body rows so column alignment stays accurate
        var activeRowSpans: [Int: Int] = [:] // col -> remaining rows after current

        for rowIndex in headerCount..<table.rows.count {
            let row = table.rows[rowIndex]
            var cellEntries: [(col: Int, text: String)] = []
            var colCursor = 0

            for cell in row {
                while let rem = activeRowSpans[colCursor], rem > 0 {
                    colCursor += 1
                }
                let spanCols = max(1, cell.colSpan)
                let spanRows = max(1, cell.rowSpan)
                if spanRows > 1 {
                    for dc in 0..<spanCols {
                        activeRowSpans[colCursor + dc] = spanRows - 1
                    }
                }
                let text = renderTableCell(cell.content)
                cellEntries.append((col: colCursor, text: text))
                colCursor += spanCols
            }

            // Decrement active rowSpans for next row
            for (c, rem) in activeRowSpans {
                if rem <= 1 { activeRowSpans.removeValue(forKey: c) }
                else { activeRowSpans[c] = rem - 1 }
            }

            guard let rowSentence = formatTableRow(cellEntries: cellEntries, columnHeaders: columnHeaders) else {
                continue
            }

            let rowPos = TextPosition(row: rowIndex, inline: 0, offset: 0)
            let isLastRow = (rowIndex == table.rows.count - 1)
            let chunks = splitPlainText(rowSentence, maxLength: SentenceSplitter.maxSpokenCharacters)
            for (i, chunk) in chunks.enumerated() {
                appendUtterance(
                    blockID: blockID,
                    kind: .table,
                    spokenText: chunk,
                    start: rowPos,
                    end: rowPos,
                    pauseAfter: (isLastRow && i == chunks.count - 1) ? 0.35 : (i == chunks.count - 1 ? 0.25 : 0.15)
                )
            }
        }
    }

    private func buildColumnHeaders(rows: [[TableCell]]) -> [Int: String] {
        guard !rows.isEmpty else { return [:] }
        var occupied: Set<String> = []
        var labelsByCol: [Int: [String]] = [:]

        for (r, row) in rows.enumerated() {
            var c = 0
            for cell in row {
                while occupied.contains("\(r):\(c)") {
                    c += 1
                }
                let cSpan = max(1, cell.colSpan)
                let rSpan = max(1, cell.rowSpan)
                let label = renderTableCell(cell.content)

                for dr in 0..<rSpan where r + dr < rows.count {
                    for dc in 0..<cSpan {
                        occupied.insert("\(r + dr):\(c + dc)")
                    }
                }
                if !label.isEmpty && !isDashOnly(label) {
                    for dc in 0..<cSpan {
                        var existing = labelsByCol[c + dc, default: []]
                        if existing.last != label {
                            existing.append(label)
                        }
                        labelsByCol[c + dc] = existing
                    }
                }
                c += cSpan
            }
        }

        var result: [Int: String] = [:]
        for (col, parts) in labelsByCol {
            result[col] = parts.joined(separator: " ")
        }
        return result
    }

    private func formatTableRow(cellEntries: [(col: Int, text: String)], columnHeaders: [Int: String]) -> String? {
        guard !cellEntries.isEmpty else { return nil }

        // Group/section subheader row (single cell spanning columns)
        if cellEntries.count == 1 {
            let single = cellEntries[0].text
            guard !single.isEmpty && !isDashOnly(single) else { return nil }
            return ensureTerminalPunctuation(single)
        }

        let first = cellEntries[0].text
        let hasFirst = !first.isEmpty && !isDashOnly(first)

        var pairs: [String] = []
        for entry in cellEntries.dropFirst() {
            let val = entry.text
            guard !val.isEmpty && !isDashOnly(val) else { continue }
            if let header = columnHeaders[entry.col], !header.isEmpty {
                // "Macro F 1 78.4" runs together when spoken; a colon gives the voice a beat.
                let headerEndsInDigit = header.last?.isNumber ?? false
                let valueStartsWithDigit = val.first?.isNumber ?? false
                pairs.append(headerEndsInDigit && valueStartsWithDigit ? "\(header): \(val)" : "\(header) \(val)")
            } else {
                pairs.append(val)
            }
        }

        if hasFirst && !pairs.isEmpty {
            return "\(first): \(pairs.joined(separator: ", "))."
        } else if hasFirst {
            return ensureTerminalPunctuation(first)
        } else if !pairs.isEmpty {
            return "\(pairs.joined(separator: ", "))."
        }
        return nil
    }

    private func renderTableCell(_ inlines: [Inline]) -> String {
        let map = SentenceSplitter.InlineIndexMap(inlines: inlines)
        return renderSpoken(in: map, range: 0..<map.totalCharCount, skipCitations: settings.skipCitations, stripTrailingFootnoteSymbols: true)
    }

    private func isDashOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let dashChars = CharacterSet(charactersIn: "-–—−")
        return trimmed.unicodeScalars.allSatisfy { dashChars.contains($0) || CharacterSet.whitespaces.contains($0) }
    }

    // MARK: - Figures, Code, References

    private mutating func emitFigure(_ figure: Figure, blockID: String) {
        guard settings.readFigureCaptions else { return }

        let captionSpoken = renderInlineArray(figure.caption)
        let labelSpoken = figure.label.map { TextNormalizer.normalize($0) }?.trimmingCharacters(in: .whitespacesAndNewlines)

        let full: String
        if let labelSpoken, !labelSpoken.isEmpty {
            if captionSpoken.isEmpty {
                full = ensureTerminalPunctuation(labelSpoken)
            } else if captionSpoken.lowercased().hasPrefix(labelSpoken.lowercased()) {
                full = captionSpoken
            } else {
                full = "\(labelSpoken): \(captionSpoken)"
            }
        } else if !captionSpoken.isEmpty {
            full = captionSpoken.lowercased().hasPrefix("figure") ? captionSpoken : "Figure: \(captionSpoken)"
        } else {
            return
        }

        let chunks = splitPlainText(full, maxLength: SentenceSplitter.maxSpokenCharacters)
        for (i, chunk) in chunks.enumerated() {
            appendUtterance(
                blockID: blockID,
                kind: .caption,
                spokenText: chunk,
                pauseAfter: i == chunks.count - 1 ? 0.35 : 0.15
            )
        }
    }

    private mutating func emitCode(caption: [Inline]?, text: String, blockID: String) {
        let captionSpoken = caption.map { renderInlineArray($0) } ?? ""
        if !settings.readCode {
            let spoken = captionSpoken.isEmpty ? "Code listing" : "Code listing: \(captionSpoken)"
            let chunks = splitPlainText(spoken, maxLength: SentenceSplitter.maxSpokenCharacters)
            for (i, chunk) in chunks.enumerated() {
                appendUtterance(
                    blockID: blockID,
                    kind: .code,
                    spokenText: chunk,
                    pauseAfter: i == chunks.count - 1 ? 0.35 : 0.15
                )
            }
            return
        }

        if !captionSpoken.isEmpty {
            appendUtterance(
                blockID: blockID,
                kind: .code,
                spokenText: "Code listing: \(captionSpoken)",
                pauseAfter: 0.25
            )
        }
        let normalizedCode = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedCode.isEmpty else { return }
        let chunks = splitPlainText(normalizedCode, maxLength: SentenceSplitter.maxSpokenCharacters)
        for (i, chunk) in chunks.enumerated() {
            appendUtterance(
                blockID: blockID,
                kind: .code,
                spokenText: chunk,
                pauseAfter: i == chunks.count - 1 ? 0.35 : 0.15
            )
        }
    }

    private mutating func emitReference(label: String?, content: [Inline], blockID: String) {
        guard settings.readReferences else { return }
        let map = SentenceSplitter.InlineIndexMap(inlines: content)
        let body = renderSpoken(in: map, range: 0..<map.totalCharCount, skipCitations: false)
        guard !body.isEmpty else { return }

        let spoken: String
        if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix(cleanLabel) {
                spoken = body
            } else {
                spoken = "\(cleanLabel) \(body)"
            }
        } else {
            spoken = body
        }

        let chunks = splitPlainText(spoken, maxLength: SentenceSplitter.maxSpokenCharacters)
        for (i, chunk) in chunks.enumerated() {
            appendUtterance(
                blockID: blockID,
                kind: .reference,
                spokenText: chunk,
                pauseAfter: i == chunks.count - 1 ? 0.25 : 0.15
            )
        }
    }

    // MARK: - Inline Rendering & Citation Cleanup

    private func renderInlineArray(_ inlines: [Inline], stripTrailingFootnoteSymbols: Bool = false) -> String {
        let map = SentenceSplitter.InlineIndexMap(inlines: inlines)
        return renderSpoken(
            in: map,
            range: 0..<map.totalCharCount,
            skipCitations: settings.skipCitations,
            stripTrailingFootnoteSymbols: stripTrailingFootnoteSymbols
        )
    }

    private func renderSpoken(
        in map: SentenceSplitter.InlineIndexMap,
        range: Range<Int>,
        skipCitations: Bool,
        stripTrailingFootnoteSymbols: Bool = false
    ) -> String {
        var buffer = ""
        var droppedCitation = false

        for span in map.spans {
            guard span.charCount > 0 else { continue }
            let lo = max(range.lowerBound, span.charStart)
            let hi = min(range.upperBound, span.charEnd)
            guard lo < hi else { continue }

            switch span.inline {
            case .text(let full, let style):
                // Superscript footnote marks ("R2Vul¹", "CoT*", "SFT†") are silent.
                if style.contains(.superscript), isFootnoteMark(full) { continue }
                let slice = map.text(in: lo..<hi)
                buffer += slice

            case .citation:
                if skipCitations {
                    droppedCitation = true
                } else {
                    appendWordChunk("citation", to: &buffer)
                }

            case .crossRef(let display, _):
                let norm = TextNormalizer.normalize(display)
                appendWordChunk(norm, to: &buffer)

            case .footnoteRef:
                // Footnote markers are silent in main flow
                break

            case .math(let latex, let fallbackText):
                let trimmedFallback = fallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedLatex = latex?.trimmingCharacters(in: .whitespacesAndNewlines)
                if stripTrailingFootnoteSymbols,
                   (trimmedFallback == "†" || trimmedFallback == "‡" || trimmedLatex == #"\dagger"# || trimmedLatex == #"\ddagger"#) {
                    continue
                }
                let spokenMath: String
                if let trimmedLatex, !trimmedLatex.isEmpty {
                    spokenMath = LatexSpeech.verbalize(trimmedLatex)
                } else {
                    spokenMath = fallbackText
                }
                appendWordChunk(spokenMath, to: &buffer)

            case .link(let text, _):
                buffer += text
            }
        }

        if stripTrailingFootnoteSymbols {
            buffer = buffer
                .replacingOccurrences(of: #"(?:\s*superscript)?\s*(?:double\s+)?dagger\b"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "†", with: "")
                .replacingOccurrences(of: "‡", with: "")
        }

        if droppedCitation {
            buffer = cleanCitationArtifacts(buffer)
        }

        let normalized = TextNormalizer.normalize(abbreviations?.apply(buffer) ?? buffer)
        let final = droppedCitation ? cleanCitationArtifacts(normalized) : normalized

        // Skip punctuation-only remnants
        if final.unicodeScalars.allSatisfy({ !CharacterSet.alphanumerics.contains($0) }) {
            return ""
        }
        return final
    }

    private func appendWordChunk(_ chunk: String, to buffer: inout String) {
        let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let prevLast = buffer.last, let nextFirst = trimmed.first {
            let needsLeadingSpace = (prevLast.isLetter || prevLast.isNumber) && (nextFirst.isLetter || nextFirst.isNumber)
            if needsLeadingSpace {
                buffer.append(" ")
            }
        }
        buffer += trimmed
    }

    private func cleanCitationArtifacts(_ raw: String) -> String {
        var s = raw
        let patterns: [(String, String)] = [
            (#"\(\s*(?:e\.g\.|i\.e\.|cf\.|see|for example|that is)[,;:\s]*\)"#, ""),
            (#"\(\s*[,;.\-–—\s]*\)"#, ""),
            (#"\[\s*[,;.\-–—\s]*\]"#, ""),
            (#"([(\[])\s*[,;]+\s*"#, "$1"),
            (#"\s*[,;]+\s*([)\]])"#, "$1"),
            (#",\s*,"#, ","),
            (#";\s*;"#, ";"),
            (#"[,;]\s*\."#, "."),
            (#"\s+([.,;:!?])"#, "$1"),
            (#"[ \t\r\n]+"#, " "),
        ]
        // Run two passes in case removing inner parens exposes outer punctuation
        for _ in 0..<2 {
            for (pattern, template) in patterns {
                s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Plain String Helpers

    private func splitIntoSentenceChunks(_ text: String) -> [(text: String, isSentenceEnd: Bool)] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let inlines: [Inline] = [.text(trimmed)]
        let map = SentenceSplitter.InlineIndexMap(inlines: inlines)
        let sentences = SentenceSplitter.splitSentences(in: map)
        var result: [(text: String, isSentenceEnd: Bool)] = []
        for sentenceRange in sentences {
            let subRanges = SentenceSplitter.splitIfTooLong(sentenceRange, in: map) { r in
                map.text(in: r)
            }
            for (i, subRange) in subRanges.enumerated() {
                let chunk = map.text(in: subRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !chunk.isEmpty {
                    result.append((chunk, i == subRanges.count - 1))
                }
            }
        }
        return result
    }

    private func splitPlainText(_ text: String, maxLength: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.count > maxLength else { return [trimmed] }

        let inlines: [Inline] = [.text(trimmed)]
        let map = SentenceSplitter.InlineIndexMap(inlines: inlines)
        let ranges = SentenceSplitter.splitIfTooLong(0..<map.totalCharCount, in: map, maxLength: maxLength) { r in
            map.text(in: r)
        }
        return ranges.map { map.text(in: $0) }.filter { !$0.isEmpty }
    }

    private func ensureTerminalPunctuation(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        if let last = t.last, ".!?".contains(last) {
            return t
        }
        return t + "."
    }

    private mutating func appendUtterance(
        blockID: String,
        kind: UtteranceKind,
        spokenText: String,
        start: TextPosition? = nil,
        end: TextPosition? = nil,
        pauseAfter: Double
    ) {
        let clean = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        utterances.append(
            Utterance(
                id: utterances.count,
                blockID: blockID,
                kind: kind,
                spokenText: clean,
                start: start,
                end: end,
                pauseAfter: pauseAfter
            )
        )
    }
}

/// A short superscript token used as a footnote/annotation mark: "1", "12", "*", "†", "a", "1,2".
func isFootnoteMark(_ text: String) -> Bool {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty, t.count <= 4 else { return false }
    if t.allSatisfy({ "*†‡§¶♯#".contains($0) }) { return true }
    if t.allSatisfy({ $0.isNumber || $0 == "," }) { return true }
    return t.count == 1 && t.first!.isLowercase
}
