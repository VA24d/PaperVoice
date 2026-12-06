import Foundation
import PaperModel
import SpeechScript

/// A section-aware passage extracted from a `Paper` in reading order.
public struct PaperChunk: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let text: String
    public let blockIDs: [String]
    public let primaryBlockID: String
    public let sectionHeadingPath: [String]
    public let pageIndex: Int?
    /// Normalized explicit reference keys associated with this chunk, e.g. "table:1", "equation:2", "section:4.1".
    public let explicitTargetKeys: [String]
    /// Mapping from explicit target key to the specific block ID in this chunk that owns it.
    public let explicitBlockIDByKey: [String: String]

    public init(
        id: String,
        text: String,
        blockIDs: [String],
        primaryBlockID: String,
        sectionHeadingPath: [String],
        pageIndex: Int? = nil,
        explicitTargetKeys: [String] = [],
        explicitBlockIDByKey: [String: String] = [:]
    ) {
        self.id = id
        self.text = text
        self.blockIDs = blockIDs
        self.primaryBlockID = primaryBlockID
        self.sectionHeadingPath = sectionHeadingPath
        self.pageIndex = pageIndex
        self.explicitTargetKeys = explicitTargetKeys
        self.explicitBlockIDByKey = explicitBlockIDByKey
    }
}

/// Splits a `Paper` into section-aware chunks of ~500-900 characters in reading order.
public struct PaperChunker: Sendable {
    public let targetMinChars: Int
    public let targetMaxChars: Int
    public let includeReferences: Bool

    public init(
        targetMinChars: Int = 500,
        targetMaxChars: Int = 900,
        includeReferences: Bool = false
    ) {
        self.targetMinChars = max(100, targetMinChars)
        self.targetMaxChars = max(self.targetMinChars, targetMaxChars)
        self.includeReferences = includeReferences
    }

    public func chunk(paper: Paper) -> [PaperChunk] {
        let ordered = paper.inReadingOrder()

        struct HeadingEntry {
            let level: Int
            let title: String
            let blockID: String
            let sectionKey: String?
        }

        struct BlockPiece {
            let blockID: String
            let text: String
            let pageIndex: Int?
            let explicitKeys: [String]
        }

        var chunks: [PaperChunk] = []
        var headingStack: [HeadingEntry] = []
        var pendingHeadingIDs: [String] = []
        var pendingHeadingKeys: [(key: String, blockID: String)] = []

        var bufferPieces: [BlockPiece] = []
        var bufferCharCount = 0
        var currentSectionPath: [String] = []

        func flushBuffer() {
            guard !bufferPieces.isEmpty else { return }

            var orderedBlockIDs: [String] = []
            var seenIDs: Set<String> = []
            for hID in pendingHeadingIDs where seenIDs.insert(hID).inserted {
                orderedBlockIDs.append(hID)
            }
            for piece in bufferPieces where seenIDs.insert(piece.blockID).inserted {
                orderedBlockIDs.append(piece.blockID)
            }

            let primaryID = bufferPieces.first?.blockID ?? orderedBlockIDs.first ?? ""
            let pageIdx = bufferPieces.compactMap(\.pageIndex).first

            var explicitKeys: [String] = []
            var explicitByKey: [String: String] = [:]
            var seenKeys: Set<String> = []

            for (key, hBlockID) in pendingHeadingKeys where seenKeys.insert(key).inserted {
                explicitKeys.append(key)
                explicitByKey[key] = hBlockID
            }
            for entry in headingStack {
                if let key = entry.sectionKey, seenKeys.insert(key).inserted {
                    explicitKeys.append(key)
                    explicitByKey[key] = entry.blockID
                }
            }
            for piece in bufferPieces {
                for key in piece.explicitKeys where seenKeys.insert(key).inserted {
                    explicitKeys.append(key)
                    explicitByKey[key] = piece.blockID
                }
            }

            let joinedText = bufferPieces.map(\.text).joined(separator: "\n\n")
            let chunkID = "c\(chunks.count)"
            chunks.append(PaperChunk(
                id: chunkID,
                text: joinedText,
                blockIDs: orderedBlockIDs,
                primaryBlockID: primaryID,
                sectionHeadingPath: currentSectionPath,
                pageIndex: pageIdx,
                explicitTargetKeys: explicitKeys,
                explicitBlockIDByKey: explicitByKey
            ))

            bufferPieces.removeAll(keepingCapacity: true)
            bufferCharCount = 0
            pendingHeadingIDs.removeAll(keepingCapacity: true)
            pendingHeadingKeys.removeAll(keepingCapacity: true)
        }

        for block in ordered.blocks {
            if !includeReferences && (block.role == .references || isReferenceKind(block.kind)) {
                continue
            }

            if case .heading(let level, let number, let text) = block.kind {
                flushBuffer()

                let cleanText = cleanWhitespace(text)
                let cleanNum = number?.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = [cleanNum, cleanText]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")

                while let last = headingStack.last, last.level >= level {
                    headingStack.removeLast()
                }
                let sectionKey = Self.normalizedSectionKey(number: cleanNum, text: cleanText)
                if !displayTitle.isEmpty {
                    headingStack.append(HeadingEntry(
                        level: level,
                        title: displayTitle,
                        blockID: block.id,
                        sectionKey: sectionKey
                    ))
                }
                currentSectionPath = headingStack.map(\.title)
                if currentSectionPath.isEmpty && block.role == .abstract {
                    currentSectionPath = ["Abstract"]
                }
                pendingHeadingIDs.append(block.id)
                if let sectionKey {
                    pendingHeadingKeys.append((sectionKey, block.id))
                }
                continue
            }

            // Ensure Abstract blocks get a meaningful section path even without an explicit Abstract heading.
            if currentSectionPath.isEmpty && block.role == .abstract {
                currentSectionPath = ["Abstract"]
            }

            let renderedPieces = renderBlock(block)
            guard !renderedPieces.isEmpty else { continue }

            for piece in renderedPieces {
                let separatorCost = bufferPieces.isEmpty ? 0 : 2
                let projected = bufferCharCount + separatorCost + piece.text.count

                if !bufferPieces.isEmpty && projected > targetMaxChars && bufferCharCount >= targetMinChars {
                    flushBuffer()
                } else if !bufferPieces.isEmpty && projected > targetMaxChars + 120 {
                    // Avoid oversized chunks even when the first piece was short.
                    flushBuffer()
                }

                bufferPieces.append(BlockPiece(
                    blockID: block.id,
                    text: piece.text,
                    pageIndex: block.pageIndex,
                    explicitKeys: piece.explicitKeys
                ))
                bufferCharCount += (bufferPieces.count == 1 ? 0 : 2) + piece.text.count

                if bufferCharCount >= targetMaxChars {
                    flushBuffer()
                }
            }
        }

        flushBuffer()
        return chunks
    }

    // MARK: - Block Rendering

    private struct RenderedPiece {
        let text: String
        let explicitKeys: [String]
    }

    private func isReferenceKind(_ kind: BlockKind) -> Bool {
        if case .reference = kind { return true }
        return false
    }

    private func renderBlock(_ block: Block) -> [RenderedPiece] {
        switch block.kind {
        case .heading:
            return []

        case .paragraph(let inlines):
            let text = cleanWhitespace(renderInlines(inlines))
            guard !text.isEmpty else { return [] }
            return splitLongText(text, explicitKeys: [])

        case .list(let ordered, let items):
            let lines = items.enumerated().compactMap { idx, item -> String? in
                let t = cleanWhitespace(renderInlines(item))
                guard !t.isEmpty else { return nil }
                return ordered ? "\(idx + 1). \(t)" : "- \(t)"
            }
            guard !lines.isEmpty else { return [] }
            return splitLongLines(lines, prefix: nil, explicitKeys: [])

        case .table(let table):
            let keys = Self.normalizedFloatKeys(label: table.label, kind: "table")
            let renderedLines = renderTableLines(table)
            guard !renderedLines.header.isEmpty || !renderedLines.rows.isEmpty else { return [] }
            if renderedLines.rows.isEmpty {
                return splitLongText(renderedLines.header, explicitKeys: keys)
            }
            return splitLongLines(
                renderedLines.rows,
                prefix: renderedLines.header.isEmpty ? nil : renderedLines.header,
                explicitKeys: keys
            )

        case .figure(let figure):
            let keys = Self.normalizedFloatKeys(label: figure.label, kind: "figure")
            let label = figure.label.map(cleanWhitespace) ?? ""
            let caption = cleanWhitespace(renderInlines(figure.caption))
            let combined: String
            if !label.isEmpty && !caption.isEmpty {
                combined = caption.lowercased().hasPrefix(label.lowercased()) ? caption : "\(label): \(caption)"
            } else {
                combined = !caption.isEmpty ? caption : label
            }
            guard !combined.isEmpty else { return [] }
            return splitLongText(combined, explicitKeys: keys)

        case .equation(let equation):
            let keys = Self.normalizedEquationKeys(number: equation.number)
            let number = equation.number.map(cleanWhitespace) ?? ""
            let label = number.isEmpty ? "Equation" : "Equation \(number)"

            let latex = equation.latex?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let raw = equation.rawText.map(cleanWhitespace) ?? ""

            var parts: [String] = []
            if !latex.isEmpty {
                parts.append("\(label): \(latex)")
                let verbal = cleanWhitespace(LatexSpeech.verbalize(latex))
                if !verbal.isEmpty {
                    parts.append("In words: \(verbal)")
                }
            } else if !raw.isEmpty {
                parts.append("\(label): \(raw)")
            }
            let text = parts.joined(separator: "\n")
            guard !text.isEmpty else { return [] }
            return splitLongText(text, explicitKeys: keys)

        case .code(let caption, let codeText):
            let cap = caption.map { cleanWhitespace(renderInlines($0)) } ?? ""
            let trimmedCode = codeText.trimmingCharacters(in: .whitespacesAndNewlines)
            let combined = [cap.isEmpty ? nil : "Code: \(cap)", trimmedCode.isEmpty ? nil : trimmedCode]
                .compactMap { $0 }
                .joined(separator: "\n")
            guard !combined.isEmpty else { return [] }
            return splitLongText(combined, explicitKeys: [])

        case .reference(let label, let content):
            let body = cleanWhitespace(renderInlines(content))
            let lbl = label.map(cleanWhitespace) ?? ""
            let combined = [lbl.isEmpty ? nil : lbl, body.isEmpty ? nil : body]
                .compactMap { $0 }
                .joined(separator: " ")
            guard !combined.isEmpty else { return [] }
            return splitLongText(combined, explicitKeys: [])
        }
    }

    private func renderInlines(_ inlines: [Inline]) -> String {
        inlines.map { inline in
            switch inline {
            case .math(let latex, let fallback):
                let trimmedFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedFallback.isEmpty {
                    return trimmedFallback
                }
                if let latex, !latex.isEmpty {
                    let verbal = LatexSpeech.verbalize(latex)
                    return verbal.isEmpty ? latex : verbal
                }
                return ""
            default:
                return inline.displayText
            }
        }.joined()
    }

    private func renderTableLines(_ table: Table) -> (header: String, rows: [String]) {
        let label = table.label.map(cleanWhitespace) ?? ""
        let caption = cleanWhitespace(renderInlines(table.caption))
        let titleLine: String
        if !label.isEmpty && !caption.isEmpty {
            titleLine = caption.lowercased().hasPrefix(label.lowercased()) ? caption : "\(label): \(caption)"
        } else {
            titleLine = !caption.isEmpty ? caption : label
        }

        let headerCount: Int
        if table.headerRowCount > 0 {
            headerCount = min(table.headerRowCount, table.rows.count)
        } else if table.rows.first?.allSatisfy(\.isHeader) == true {
            headerCount = 1
        } else {
            headerCount = 0
        }

        var columnHeaders: [String] = []
        if headerCount > 0 {
            var expandedHeaderRows: [[String]] = []
            for row in table.rows.prefix(headerCount) {
                var expanded: [String] = []
                for cell in row {
                    let cellStr = cleanWhitespace(renderInlines(cell.content))
                    let span = max(1, cell.colSpan)
                    for _ in 0..<span {
                        expanded.append(cellStr)
                    }
                }
                expandedHeaderRows.append(expanded)
            }
            let maxCols = expandedHeaderRows.map(\.count).max() ?? 0
            columnHeaders = (0..<maxCols).map { colIdx in
                var parts: [String] = []
                for row in expandedHeaderRows where colIdx < row.count {
                    let val = row[colIdx]
                    if !val.isEmpty && parts.last != val {
                        parts.append(val)
                    }
                }
                return parts.joined(separator: " / ")
            }
        }

        var rowStrings: [String] = []
        for row in table.rows.dropFirst(headerCount) {
            var colIdx = 0
            var pairs: [String] = []
            for cell in row {
                let value = cleanWhitespace(renderInlines(cell.content))
                let span = max(1, cell.colSpan)
                if !value.isEmpty {
                    let colHeader = colIdx < columnHeaders.count ? columnHeaders[colIdx] : ""
                    if !colHeader.isEmpty {
                        pairs.append("\(colHeader): \(value)")
                    } else {
                        pairs.append(value)
                    }
                }
                colIdx += span
            }
            if !pairs.isEmpty {
                rowStrings.append(pairs.joined(separator: " | "))
            }
        }

        for note in table.notes {
            let noteText = cleanWhitespace(renderInlines(note))
            if !noteText.isEmpty {
                rowStrings.append("Note: \(noteText)")
            }
        }

        return (titleLine, rowStrings)
    }

    // MARK: - Splitting Oversized Blocks

    private func splitLongLines(
        _ lines: [String],
        prefix: String?,
        explicitKeys: [String]
    ) -> [RenderedPiece] {
        var pieces: [RenderedPiece] = []
        var current: [String] = []
        let prefixCost = prefix.map { $0.count + 1 } ?? 0
        var currentLen = prefixCost

        func flush() {
            guard !current.isEmpty else { return }
            let body = current.joined(separator: "\n")
            let full = prefix.map { "\($0)\n\(body)" } ?? body
            pieces.append(RenderedPiece(text: full, explicitKeys: explicitKeys))
            current.removeAll(keepingCapacity: true)
            currentLen = prefixCost
        }

        for line in lines {
            if line.count + prefixCost > targetMaxChars {
                flush()
                let budget = max(200, targetMaxChars - prefixCost)
                for sub in splitTextAtBoundaries(line, maxLength: budget) {
                    let full = prefix.map { "\($0)\n\(sub)" } ?? sub
                    pieces.append(RenderedPiece(text: full, explicitKeys: explicitKeys))
                }
                continue
            }

            let addLen = (current.isEmpty ? 0 : 1) + line.count
            if !current.isEmpty && currentLen + addLen > targetMaxChars {
                flush()
            }
            current.append(line)
            currentLen += (current.count == 1 ? 0 : 1) + line.count
        }

        flush()
        return pieces
    }

    private func splitLongText(_ text: String, explicitKeys: [String]) -> [RenderedPiece] {
        guard text.count > targetMaxChars else {
            return [RenderedPiece(text: text, explicitKeys: explicitKeys)]
        }
        return splitTextAtBoundaries(text, maxLength: targetMaxChars).map {
            RenderedPiece(text: $0, explicitKeys: explicitKeys)
        }
    }

    private func splitTextAtBoundaries(_ text: String, maxLength: Int) -> [String] {
        guard text.count > maxLength else { return [text] }
        var result: [String] = []
        var remaining = text[text.startIndex...]

        while remaining.count > maxLength {
            let limitIdx = remaining.index(remaining.startIndex, offsetBy: maxLength)
            let window = remaining[..<limitIdx]

            var splitIdx: String.Index?
            if let sentenceEnd = window.range(of: #"[.!?]\s+"#, options: [.regularExpression, .backwards]) {
                let candidate = sentenceEnd.upperBound
                if remaining.distance(from: remaining.startIndex, to: candidate) >= maxLength / 3 {
                    splitIdx = candidate
                }
            }
            if splitIdx == nil, let space = window.lastIndex(where: \.isWhitespace) {
                if remaining.distance(from: remaining.startIndex, to: space) >= maxLength / 3 {
                    splitIdx = space
                }
            }
            let cut = splitIdx ?? limitIdx
            let piece = remaining[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty {
                result.append(piece)
            }
            remaining = remaining[cut...].drop(while: \.isWhitespace)
        }

        let tail = remaining.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            result.append(tail)
        }
        return result
    }

    private func cleanWhitespace(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Explicit Reference Key Extraction

    static func normalizedFloatKeys(label: String?, kind: String) -> [String] {
        guard let label else { return [] }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let pattern = kind == "table"
            ? #"(?:tables?|tabs?\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?"#
            : #"(?:figures?|figs?\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?"#

        if let id = firstCapture(pattern: pattern, in: trimmed) {
            return ["\(kind):\(id.lowercased())"]
        }
        let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ".:()[] "))
        return cleaned.isEmpty ? [] : ["\(kind):\(cleaned.lowercased())"]
    }

    static func normalizedEquationKeys(number: String?) -> [String] {
        guard let number else { return [] }
        let cleaned = number
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]{}.:")))
        guard !cleaned.isEmpty else { return [] }
        return ["equation:\(cleaned.lowercased())"]
    }

    static func normalizedSectionKey(number: String?, text: String) -> String? {
        if let number {
            let cleaned = number
                .replacingOccurrences(of: #"^(?:section|sec\.?|appendix)\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".:()")))
            if !cleaned.isEmpty {
                return "section:\(cleaned.lowercased())"
            }
        }
        if let id = firstCapture(pattern: #"^(?:section|sec\.?)\s*([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\b"#, in: text) {
            return "section:\(id.lowercased())"
        }
        return nil
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}
