import Foundation
import PaperModel

// MARK: - Core Position & Selector Types

/// A text position anchored to a specific block in a `Paper`.
public struct BlockTextPosition: Codable, Sendable, Hashable {
    public var blockID: String
    public var position: TextPosition
    /// Logical 0-based column index when pointing inside a table row cell (`nil` for caption or non-table blocks).
    public var column: Int?

    public init(blockID: String, position: TextPosition, column: Int? = nil) {
        self.blockID = blockID
        self.position = position
        self.column = column
    }

    public init(
        blockID: String,
        item: Int? = nil,
        row: Int? = nil,
        column: Int? = nil,
        inline: Int = 0,
        offset: Int = 0
    ) {
        self.blockID = blockID
        self.position = TextPosition(item: item, row: row, inline: inline, offset: offset)
        self.column = column
    }
}

/// Cell-based rectangular selection inside a `Table` block (single cell, row, column, or block of cells).
public struct TableCellRange: Codable, Sendable, Hashable {
    public var startRow: Int
    public var endRow: Int
    public var startColumn: Int
    public var endColumn: Int

    public init(startRow: Int, endRow: Int, startColumn: Int, endColumn: Int) {
        self.startRow = min(startRow, endRow)
        self.endRow = max(startRow, endRow)
        self.startColumn = min(startColumn, endColumn)
        self.endColumn = max(startColumn, endColumn)
    }

    public static func singleCell(row: Int, column: Int) -> TableCellRange {
        TableCellRange(startRow: row, endRow: row, startColumn: column, endColumn: column)
    }

    public static func row(_ row: Int, columnCount: Int) -> TableCellRange {
        let maxCol = max(0, columnCount - 1)
        return TableCellRange(startRow: row, endRow: row, startColumn: 0, endColumn: maxCol)
    }

    public static func column(_ column: Int, rowCount: Int) -> TableCellRange {
        let maxRow = max(0, rowCount - 1)
        return TableCellRange(startRow: 0, endRow: maxRow, startColumn: column, endColumn: column)
    }

    public static func rect(startRow: Int, endRow: Int, startColumn: Int, endColumn: Int) -> TableCellRange {
        TableCellRange(startRow: startRow, endRow: endRow, startColumn: startColumn, endColumn: endColumn)
    }

    public func contains(row: Int, column: Int) -> Bool {
        row >= startRow && row <= endRow && column >= startColumn && column <= endColumn
    }

    public func intersects(rowStart: Int, rowSpan: Int, colStart: Int, colSpan: Int) -> Bool {
        let rowEnd = rowStart + max(1, rowSpan) - 1
        let colEnd = colStart + max(1, colSpan) - 1
        return rowStart <= endRow && rowEnd >= startRow && colStart <= endColumn && colEnd >= startColumn
    }
}

/// W3C-style TextQuoteSelector with exact text and up to 32 characters of surrounding context.
public struct TextQuoteSelector: Codable, Sendable, Hashable {
    public static let contextLength = 32

    public var exact: String
    public var prefix: String
    public var suffix: String

    public init(exact: String, prefix: String = "", suffix: String = "") {
        self.exact = exact
        self.prefix = String(prefix.suffix(Self.contextLength))
        self.suffix = String(suffix.prefix(Self.contextLength))
    }
}

/// Anchor locating an annotation inside a `Paper` in reading order (`paper.inReadingOrder()`).
public struct AnnotationAnchor: Codable, Sendable, Hashable {
    public var start: BlockTextPosition
    public var end: BlockTextPosition
    public var tableRegion: TableCellRange?
    public var wholeBlock: Bool
    public var textQuote: TextQuoteSelector
    public var sectionHint: String?

    public init(
        start: BlockTextPosition,
        end: BlockTextPosition,
        tableRegion: TableCellRange? = nil,
        wholeBlock: Bool = false,
        textQuote: TextQuoteSelector,
        sectionHint: String? = nil
    ) {
        self.start = start
        self.end = end
        self.tableRegion = tableRegion
        self.wholeBlock = wholeBlock
        self.textQuote = textQuote
        self.sectionHint = sectionHint
    }
}

/// Result of re-attaching an `AnnotationAnchor` to a (possibly re-imported) `Paper`.
public struct AnchorReattachmentResult: Sendable, Equatable {
    public enum MatchConfidence: Sendable, Equatable {
        case exactPosition
        case exactQuote
        case fuzzyQuote(score: Double)
        case orphaned
    }

    public let anchor: AnnotationAnchor
    public let confidence: MatchConfidence

    public var isAttached: Bool {
        confidence != .orphaned
    }
}

/// Resolved highlight coverage for a single block in reading order, used for rendering and export.
public struct ResolvedAnchorSegment: Sendable, Equatable {
    public enum Coverage: Sendable, Equatable {
        case wholeBlock
        case textRange(
            item: Int?,
            row: Int?,
            column: Int?,
            startInline: Int,
            startOffset: Int,
            endInline: Int,
            endOffset: Int
        )
        case tableRegion(TableCellRange)
    }

    public let blockID: String
    public let blockIndex: Int
    public let coverage: Coverage

    public init(blockID: String, blockIndex: Int, coverage: Coverage) {
        self.blockID = blockID
        self.blockIndex = blockIndex
        self.coverage = coverage
    }
}

// MARK: - Logical Table Grid

/// Resolves `TableCell.colSpan` and `TableCell.rowSpan` into logical 2D coordinates.
public struct TableGrid: Sendable {
    public struct CellSlot: Sendable, Hashable {
        public let arrayRow: Int
        public let arrayColumn: Int
        public let gridRow: Int
        public let gridColumn: Int
        public let rowSpan: Int
        public let colSpan: Int
        public let cell: TableCell
    }

    public let rowCount: Int
    public let columnCount: Int
    public let slots: [CellSlot]
    private let gridIndexByCoord: [GridCoord: Int]
    private let slotIndexByArrayCoord: [GridCoord: Int]

    private struct GridCoord: Hashable {
        let row: Int
        let col: Int
    }

    public init(table: Table) {
        var occupied: [GridCoord: Int] = [:]
        var builtSlots: [CellSlot] = []
        var arrayLookup: [GridCoord: Int] = [:]
        var maxCol = 0
        var maxRow = table.rows.count

        for (rIdx, row) in table.rows.enumerated() {
            var cCursor = 0
            for (aCol, cell) in row.enumerated() {
                while occupied[GridCoord(row: rIdx, col: cCursor)] != nil {
                    cCursor += 1
                }
                let rSpan = max(1, cell.rowSpan)
                let cSpan = max(1, cell.colSpan)
                let slotIdx = builtSlots.count
                let slot = CellSlot(
                    arrayRow: rIdx,
                    arrayColumn: aCol,
                    gridRow: rIdx,
                    gridColumn: cCursor,
                    rowSpan: rSpan,
                    colSpan: cSpan,
                    cell: cell
                )
                builtSlots.append(slot)
                arrayLookup[GridCoord(row: rIdx, col: aCol)] = slotIdx

                for dr in 0..<rSpan {
                    for dc in 0..<cSpan {
                        occupied[GridCoord(row: rIdx + dr, col: cCursor + dc)] = slotIdx
                    }
                }
                maxRow = max(maxRow, rIdx + rSpan)
                maxCol = max(maxCol, cCursor + cSpan)
                cCursor += cSpan
            }
        }

        self.rowCount = maxRow
        self.columnCount = maxCol
        self.slots = builtSlots
        self.gridIndexByCoord = occupied
        self.slotIndexByArrayCoord = arrayLookup
    }

    public func slot(atGridRow row: Int, column col: Int) -> CellSlot? {
        guard let idx = gridIndexByCoord[GridCoord(row: row, col: col)] else { return nil }
        return slots[idx]
    }

    public func slot(atArrayRow row: Int, arrayColumn col: Int) -> CellSlot? {
        guard let idx = slotIndexByArrayCoord[GridCoord(row: row, col: col)] else { return nil }
        return slots[idx]
    }

    public func slots(in region: TableCellRange) -> [CellSlot] {
        slots.filter { slot in
            region.intersects(
                rowStart: slot.gridRow,
                rowSpan: slot.rowSpan,
                colStart: slot.gridColumn,
                colSpan: slot.colSpan
            )
        }
    }
}

// MARK: - Reading-Order Text Map & Anchor Construction

/// Maps a `Paper` in reading order (`paper.inReadingOrder()`) to linear character offsets
/// and back to exact `BlockTextPosition` coordinates.
public struct PaperTextMap: Sendable {
    public struct Segment: Sendable {
        public let charStart: Int
        public let charEnd: Int
        public let blockID: String
        public let blockIndex: Int
        public let item: Int?
        public let row: Int?
        public let column: Int?
        public let inlineIndex: Int?
        public let isAtomicUnit: Bool
        public let isWholeBlockUnit: Bool
    }

    public let orderedPaper: Paper
    public let fullText: String
    public let chars: [Character]
    public let segments: [Segment]
    public let blockIndexByID: [String: Int]
    public let sectionTitleByBlockID: [String: String]

    public init(paper: Paper) {
        let ordered = paper.inReadingOrder()
        self.orderedPaper = ordered

        var idxByID: [String: Int] = [:]
        var secByID: [String: String] = [:]
        var builtSegments: [Segment] = []
        var buffer = ""
        var cursor = 0
        var currentSection: String?

        func appendText(
            _ text: String,
            blockID: String,
            blockIndex: Int,
            item: Int? = nil,
            row: Int? = nil,
            column: Int? = nil,
            inlineIndex: Int? = nil,
            isAtomicUnit: Bool = false,
            isWholeBlockUnit: Bool = false
        ) {
            guard !text.isEmpty else { return }
            let count = text.count
            builtSegments.append(Segment(
                charStart: cursor,
                charEnd: cursor + count,
                blockID: blockID,
                blockIndex: blockIndex,
                item: item,
                row: row,
                column: column,
                inlineIndex: inlineIndex,
                isAtomicUnit: isAtomicUnit,
                isWholeBlockUnit: isWholeBlockUnit
            ))
            buffer += text
            cursor += count
        }

        func appendInlines(
            _ inlines: [Inline],
            blockID: String,
            blockIndex: Int,
            item: Int? = nil,
            row: Int? = nil,
            column: Int? = nil,
            isWholeBlockUnit: Bool = false
        ) {
            for (inlineIdx, inline) in inlines.enumerated() {
                let text = inline.displayText
                let isMath: Bool = {
                    if case .math = inline { return true }
                    return false
                }()
                appendText(
                    text,
                    blockID: blockID,
                    blockIndex: blockIndex,
                    item: item,
                    row: row,
                    column: column,
                    inlineIndex: inlineIdx,
                    isAtomicUnit: isMath,
                    isWholeBlockUnit: isWholeBlockUnit
                )
            }
        }

        func appendSeparator(_ sep: String = "\n") {
            guard !buffer.isEmpty else { return }
            buffer += sep
            cursor += sep.count
        }

        for (bIdx, block) in ordered.blocks.enumerated() {
            idxByID[block.id] = bIdx
            if case .heading(_, let num, let text) = block.kind {
                let headingTitle = [num, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                if !headingTitle.isEmpty {
                    currentSection = headingTitle
                }
            }
            if let currentSection {
                secByID[block.id] = currentSection
            }

            if bIdx > 0 {
                appendSeparator("\n")
            }

            switch block.kind {
            case .heading(_, let number, let text):
                let fullTitle = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                appendText(fullTitle, blockID: block.id, blockIndex: bIdx, inlineIndex: 0, isWholeBlockUnit: false)

            case .paragraph(let inlines):
                appendInlines(inlines, blockID: block.id, blockIndex: bIdx)

            case .list(_, let items):
                for (itemIdx, itemInlines) in items.enumerated() {
                    if itemIdx > 0 {
                        appendSeparator("\n")
                    }
                    appendInlines(itemInlines, blockID: block.id, blockIndex: bIdx, item: itemIdx)
                }

            case .equation(let eq):
                let eqText = Self.equationAnchorText(eq)
                appendText(eqText, blockID: block.id, blockIndex: bIdx, inlineIndex: 0, isAtomicUnit: true, isWholeBlockUnit: true)

            case .table(let table):
                if !table.caption.isEmpty {
                    appendInlines(table.caption, blockID: block.id, blockIndex: bIdx, item: nil, row: nil, column: nil)
                }
                let grid = TableGrid(table: table)
                for slot in grid.slots {
                    if !buffer.isEmpty && !buffer.hasSuffix("\n") {
                        appendSeparator("\t")
                    }
                    appendInlines(
                        slot.cell.content,
                        blockID: block.id,
                        blockIndex: bIdx,
                        item: nil,
                        row: slot.gridRow,
                        column: slot.gridColumn
                    )
                }
                if table.caption.isEmpty && grid.slots.isEmpty, let label = table.label {
                    appendText(label, blockID: block.id, blockIndex: bIdx, isWholeBlockUnit: true)
                }

            case .figure(let fig):
                if !fig.caption.isEmpty {
                    appendInlines(fig.caption, blockID: block.id, blockIndex: bIdx, isWholeBlockUnit: false)
                } else {
                    let fallback = fig.label ?? "Figure"
                    appendText(fallback, blockID: block.id, blockIndex: bIdx, isWholeBlockUnit: true)
                }

            case .code(let caption, let text):
                var combined = ""
                if let caption, !caption.isEmpty {
                    combined = caption.displayText
                }
                if !text.isEmpty {
                    combined = combined.isEmpty ? text : "\(combined)\n\(text)"
                }
                if combined.isEmpty { combined = "Code listing" }
                appendText(combined, blockID: block.id, blockIndex: bIdx, inlineIndex: 0, isAtomicUnit: true, isWholeBlockUnit: true)

            case .reference(_, let content):
                appendInlines(content, blockID: block.id, blockIndex: bIdx)
            }
        }

        self.fullText = buffer
        self.chars = Array(buffer)
        self.segments = builtSegments
        self.blockIndexByID = idxByID
        self.sectionTitleByBlockID = secByID
    }

    static func equationAnchorText(_ eq: Equation) -> String {
        if let latex = eq.latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
            return latex
        }
        if let raw = eq.rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        if let num = eq.number?.trimmingCharacters(in: .whitespacesAndNewlines), !num.isEmpty {
            return num
        }
        return "Equation"
    }

    /// Resolves a `BlockTextPosition` to a global character offset (clamped to valid bounds of that unit).
    public func globalCharOffset(for pos: BlockTextPosition, isEnd: Bool) -> Int? {
        guard let bIdx = blockIndexByID[pos.blockID] else { return nil }
        let block = orderedPaper.blocks[bIdx]

        // Whole-block atomic units snap to start or end of block segments.
        switch block.kind {
        case .equation, .code:
            let blockSegs = segments.filter { $0.blockIndex == bIdx }
            guard let first = blockSegs.first, let last = blockSegs.last else { return nil }
            return isEnd ? last.charEnd : first.charStart
        default:
            break
        }

        // Exact segment match
        let matching = segments.filter { seg in
            seg.blockIndex == bIdx
                && seg.item == pos.position.item
                && seg.row == pos.position.row
                && (pos.column == nil || seg.column == pos.column)
        }

        if let seg = matching.first(where: { $0.inlineIndex == pos.position.inline }) {
            let localCount = seg.charEnd - seg.charStart
            let clamped = max(0, min(pos.position.offset, localCount))
            return seg.charStart + clamped
        }

        // If inline index is out of bounds or empty, snap within matching sub-unit
        if let first = matching.first, let last = matching.last {
            return isEnd ? last.charEnd : first.charStart
        }

        // Fallback to block bounds
        let blockSegs = segments.filter { $0.blockIndex == bIdx }
        guard let first = blockSegs.first, let last = blockSegs.last else { return nil }
        return isEnd ? last.charEnd : first.charStart
    }

    /// Extracts `TextQuoteSelector` for a global character range `[charRange.lowerBound, charRange.upperBound)`.
    public func textQuote(for charRange: Range<Int>) -> TextQuoteSelector {
        let lo = max(0, min(charRange.lowerBound, chars.count))
        let hi = max(lo, min(charRange.upperBound, chars.count))
        let exact = String(chars[lo..<hi])
        let prefixLo = max(0, lo - TextQuoteSelector.contextLength)
        let prefix = String(chars[prefixLo..<lo])
        let suffixHi = min(chars.count, hi + TextQuoteSelector.contextLength)
        let suffix = String(chars[hi..<suffixHi])
        return TextQuoteSelector(exact: exact, prefix: prefix, suffix: suffix)
    }

    /// Converts a global character range back into a normalized `AnnotationAnchor`, expanding atomic units.
    public func anchor(forGlobalRange rawRange: Range<Int>) -> AnnotationAnchor? {
        guard !segments.isEmpty else { return nil }
        let lo = max(0, min(rawRange.lowerBound, chars.count))
        let hi = max(lo, min(rawRange.upperBound, chars.count))
        guard lo < hi else { return nil }

        // Find overlapping segments
        let overlapping = segments.enumerated().filter { _, seg in
            seg.charStart < hi && seg.charEnd > lo
        }
        guard let firstPair = overlapping.first, let lastPair = overlapping.last else {
            return nil
        }

        var expandedLo = lo
        var expandedHi = hi
        let firstSeg = firstPair.element
        let lastSeg = lastPair.element

        if firstSeg.isAtomicUnit || firstSeg.isWholeBlockUnit {
            expandedLo = min(expandedLo, firstSeg.charStart)
        }
        if lastSeg.isAtomicUnit || lastSeg.isWholeBlockUnit {
            expandedHi = max(expandedHi, lastSeg.charEnd)
        }

        // If spanning into/across an equation or code block, ensure the full block is included
        for seg in segments where seg.charStart < expandedHi && seg.charEnd > expandedLo {
            if seg.isWholeBlockUnit {
                expandedLo = min(expandedLo, seg.charStart)
                expandedHi = max(expandedHi, seg.charEnd)
            }
        }

        let finalOverlapping = segments.filter { $0.charStart < expandedHi && $0.charEnd > expandedLo }
        guard let startSeg = finalOverlapping.first, let endSeg = finalOverlapping.last else {
            return nil
        }

        let startOffset = max(0, expandedLo - startSeg.charStart)
        let endOffset = min(endSeg.charEnd - endSeg.charStart, expandedHi - endSeg.charStart)

        let startPos = BlockTextPosition(
            blockID: startSeg.blockID,
            item: startSeg.item,
            row: startSeg.row,
            column: startSeg.column,
            inline: startSeg.inlineIndex ?? 0,
            offset: startOffset
        )
        let endPos = BlockTextPosition(
            blockID: endSeg.blockID,
            item: endSeg.item,
            row: endSeg.row,
            column: endSeg.column,
            inline: endSeg.inlineIndex ?? 0,
            offset: endOffset
        )

        var tableRegion: TableCellRange?
        if startSeg.blockID == endSeg.blockID,
           case .table = orderedPaper.blocks[startSeg.blockIndex].kind,
           let r1 = startSeg.row, let c1 = startSeg.column,
           let r2 = endSeg.row, let c2 = endSeg.column,
           (r1 != r2 || c1 != c2) {
            tableRegion = TableCellRange(startRow: r1, endRow: r2, startColumn: c1, endColumn: c2)
        }

        let isWholeBlock = startSeg.blockID == endSeg.blockID && (startSeg.isWholeBlockUnit || endSeg.isWholeBlockUnit)
        let quote = textQuote(for: expandedLo..<expandedHi)
        let sectionHint = sectionTitleByBlockID[startSeg.blockID]

        return AnnotationAnchor(
            start: startPos,
            end: endPos,
            tableRegion: tableRegion,
            wholeBlock: isWholeBlock,
            textQuote: quote,
            sectionHint: sectionHint
        )
    }
}

// MARK: - Anchor Construction, Resolution, and Re-anchoring

extension AnnotationAnchor {
    /// Creates a normalized `AnnotationAnchor` between two `BlockTextPosition`s in reading order (`paper.inReadingOrder()`).
    /// Automatically enforces reading order, expands atomic inline math/equations/figures/code, and populates the W3C `TextQuoteSelector`.
    public static func make(
        from rawStart: BlockTextPosition,
        to rawEnd: BlockTextPosition,
        in paper: Paper
    ) -> AnnotationAnchor? {
        let map = PaperTextMap(paper: paper)
        guard let startBlockIdx = map.blockIndexByID[rawStart.blockID],
              let endBlockIdx = map.blockIndexByID[rawEnd.blockID] else {
            return nil
        }

        // Normalize block + position order
        let orderedEndpoints = normalizeOrder(rawStart, rawEnd, startBlockIdx: startBlockIdx, endBlockIdx: endBlockIdx)
        let start = orderedEndpoints.0
        let end = orderedEndpoints.1
        let sBlockIdx = map.blockIndexByID[start.blockID]!
        let eBlockIdx = map.blockIndexByID[end.blockID]!

        // Single-block special cases: atomic equation/code/figure or cell-based table range
        if sBlockIdx == eBlockIdx {
            let block = map.orderedPaper.blocks[sBlockIdx]
            switch block.kind {
            case .equation:
                return makeWholeBlock(blockID: block.id, in: map)
            case .code:
                return makeWholeBlock(blockID: block.id, in: map)
            case .figure(let fig):
                // If start/end point to empty caption or start==end==0, treat as whole figure
                if fig.caption.isEmpty {
                    return makeWholeBlock(blockID: block.id, in: map)
                }
            case .table(let table):
                if let r1 = start.position.row, let r2 = end.position.row {
                    let grid = TableGrid(table: table)
                    let c1 = start.column ?? 0
                    let c2 = end.column ?? max(0, grid.columnCount - 1)
                    if r1 != r2 || c1 != c2 {
                        let region = TableCellRange(startRow: r1, endRow: r2, startColumn: c1, endColumn: c2)
                        return makeTableRegion(blockID: block.id, region: region, in: map)
                    }
                }
            default:
                break
            }
        }

        guard let lo = map.globalCharOffset(for: start, isEnd: false),
              let hi = map.globalCharOffset(for: end, isEnd: true) else {
            return nil
        }

        let orderedRange = min(lo, hi)..<max(lo, hi)
        if orderedRange.isEmpty {
            // Point inside an atomic inline math or whole block?
            if let atomicAnchor = expandZeroWidthPointIfAtomic(at: lo, in: map) {
                return atomicAnchor
            }
            return nil
        }

        return map.anchor(forGlobalRange: orderedRange)
    }

    /// Creates an anchor covering an entire block (equation, figure, code listing, heading, etc.).
    public static func makeWholeBlock(blockID: String, in paper: Paper) -> AnnotationAnchor? {
        makeWholeBlock(blockID: blockID, in: PaperTextMap(paper: paper))
    }

    private static func makeWholeBlock(blockID: String, in map: PaperTextMap) -> AnnotationAnchor? {
        guard let bIdx = map.blockIndexByID[blockID] else { return nil }
        let block = map.orderedPaper.blocks[bIdx]
        let blockSegs = map.segments.filter { $0.blockIndex == bIdx }
        let quote: TextQuoteSelector
        let startPos: BlockTextPosition
        let endPos: BlockTextPosition

        if let first = blockSegs.first, let last = blockSegs.last {
            quote = map.textQuote(for: first.charStart..<last.charEnd)
            startPos = BlockTextPosition(
                blockID: blockID,
                item: first.item,
                row: first.row,
                column: first.column,
                inline: first.inlineIndex ?? 0,
                offset: 0
            )
            endPos = BlockTextPosition(
                blockID: blockID,
                item: last.item,
                row: last.row,
                column: last.column,
                inline: last.inlineIndex ?? 0,
                offset: last.charEnd - last.charStart
            )
        } else {
            let labelText: String = switch block.kind {
            case .figure(let f): f.label ?? "Figure"
            case .equation(let e): PaperTextMap.equationAnchorText(e)
            case .code(_, let text): text
            default: blockID
            }
            quote = TextQuoteSelector(exact: labelText)
            startPos = BlockTextPosition(blockID: blockID, inline: 0, offset: 0)
            endPos = BlockTextPosition(blockID: blockID, inline: 0, offset: labelText.count)
        }

        return AnnotationAnchor(
            start: startPos,
            end: endPos,
            tableRegion: nil,
            wholeBlock: true,
            textQuote: quote,
            sectionHint: map.sectionTitleByBlockID[blockID]
        )
    }

    /// Creates a cell-based anchor inside a `Table` block (single cell, row, column, or rectangular block of cells).
    public static func makeTableRegion(
        blockID: String,
        region: TableCellRange,
        in paper: Paper
    ) -> AnnotationAnchor? {
        makeTableRegion(blockID: blockID, region: region, in: PaperTextMap(paper: paper))
    }

    private static func makeTableRegion(
        blockID: String,
        region: TableCellRange,
        in map: PaperTextMap
    ) -> AnnotationAnchor? {
        guard let bIdx = map.blockIndexByID[blockID],
              case .table(let table) = map.orderedPaper.blocks[bIdx].kind else {
            return nil
        }

        let grid = TableGrid(table: table)
        guard grid.rowCount > 0, grid.columnCount > 0 else { return nil }
        let clampedRegion = TableCellRange(
            startRow: max(0, min(region.startRow, grid.rowCount - 1)),
            endRow: max(0, min(region.endRow, grid.rowCount - 1)),
            startColumn: max(0, min(region.startColumn, grid.columnCount - 1)),
            endColumn: max(0, min(region.endColumn, grid.columnCount - 1))
        )

        let coveredSlots = grid.slots(in: clampedRegion)
        guard let firstSlot = coveredSlots.first, let lastSlot = coveredSlots.last else {
            return nil
        }

        let lastInlineIdx = max(0, lastSlot.cell.content.count - 1)
        let lastOffset = lastSlot.cell.content.last?.displayText.count ?? 0

        let startPos = BlockTextPosition(
            blockID: blockID,
            row: firstSlot.gridRow,
            column: firstSlot.gridColumn,
            inline: 0,
            offset: 0
        )
        let endPos = BlockTextPosition(
            blockID: blockID,
            row: lastSlot.gridRow,
            column: lastSlot.gridColumn,
            inline: lastInlineIdx,
            offset: lastOffset
        )

        // Build exact text across covered cells (row-grouped)
        var rowTexts: [Int: [String]] = [:]
        for slot in coveredSlots {
            let cellText = slot.cell.content.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cellText.isEmpty {
                rowTexts[slot.gridRow, default: []].append(cellText)
            }
        }
        let exact = rowTexts.keys.sorted().map { rowTexts[$0]!.joined(separator: " | ") }.joined(separator: "\n")

        let blockSegs = map.segments.filter { seg in
            seg.blockIndex == bIdx && seg.row.map { r in
                guard let c = seg.column else { return false }
                return clampedRegion.contains(row: r, column: c)
            } == true
        }
        let prefix: String
        let suffix: String
        if let firstSeg = blockSegs.first, let lastSeg = blockSegs.last {
            let prefixLo = max(0, firstSeg.charStart - TextQuoteSelector.contextLength)
            prefix = String(map.chars[prefixLo..<firstSeg.charStart])
            let suffixHi = min(map.chars.count, lastSeg.charEnd + TextQuoteSelector.contextLength)
            suffix = String(map.chars[lastSeg.charEnd..<suffixHi])
        } else {
            prefix = ""
            suffix = ""
        }

        return AnnotationAnchor(
            start: startPos,
            end: endPos,
            tableRegion: clampedRegion,
            wholeBlock: false,
            textQuote: TextQuoteSelector(exact: exact, prefix: prefix, suffix: suffix),
            sectionHint: map.sectionTitleByBlockID[blockID]
        )
    }

    private static func expandZeroWidthPointIfAtomic(at offset: Int, in map: PaperTextMap) -> AnnotationAnchor? {
        if let atomicSeg = map.segments.first(where: {
            ($0.isAtomicUnit || $0.isWholeBlockUnit) && offset >= $0.charStart && offset <= $0.charEnd
        }) {
            return map.anchor(forGlobalRange: atomicSeg.charStart..<atomicSeg.charEnd)
        }
        return nil
    }

    private static func normalizeOrder(
        _ a: BlockTextPosition,
        _ b: BlockTextPosition,
        startBlockIdx: Int,
        endBlockIdx: Int
    ) -> (BlockTextPosition, BlockTextPosition) {
        if startBlockIdx < endBlockIdx { return (a, b) }
        if startBlockIdx > endBlockIdx { return (b, a) }

        let aTuple = (
            a.position.item ?? -1,
            a.position.row ?? -1,
            a.column ?? -1,
            a.position.inline,
            a.position.offset
        )
        let bTuple = (
            b.position.item ?? -1,
            b.position.row ?? -1,
            b.column ?? -1,
            b.position.inline,
            b.position.offset
        )
        return aTuple <= bTuple ? (a, b) : (b, a)
    }

    // MARK: - Reading-Order Segment Resolution

    /// Resolves this anchor into concrete per-block coverage segments in reading order (`paper.inReadingOrder()`).
    public func resolvedSegments(in paper: Paper) -> [ResolvedAnchorSegment] {
        let ordered = paper.inReadingOrder()
        let indexByID = Dictionary(uniqueKeysWithValues: ordered.blocks.enumerated().map { ($1.id, $0) })

        guard let startIdx = indexByID[start.blockID],
              let endIdx = indexByID[end.blockID] else {
            return []
        }

        let loIdx = min(startIdx, endIdx)
        let hiIdx = max(startIdx, endIdx)
        let effectiveStart = startIdx <= endIdx ? start : end
        let effectiveEnd = startIdx <= endIdx ? end : start

        if loIdx == hiIdx {
            let block = ordered.blocks[loIdx]
            if wholeBlock {
                return [ResolvedAnchorSegment(blockID: block.id, blockIndex: loIdx, coverage: .wholeBlock)]
            }
            if let tableRegion, case .table = block.kind {
                return [ResolvedAnchorSegment(blockID: block.id, blockIndex: loIdx, coverage: .tableRegion(tableRegion))]
            }
            return resolveSingleBlockSegments(
                block: block,
                blockIndex: loIdx,
                start: effectiveStart,
                end: effectiveEnd
            )
        }

        var result: [ResolvedAnchorSegment] = []
        for idx in loIdx...hiIdx {
            let block = ordered.blocks[idx]
            if idx == loIdx {
                result.append(contentsOf: resolveTailOfBlock(block: block, blockIndex: idx, from: effectiveStart))
            } else if idx == hiIdx {
                result.append(contentsOf: resolveHeadOfBlock(block: block, blockIndex: idx, to: effectiveEnd))
            } else {
                result.append(ResolvedAnchorSegment(blockID: block.id, blockIndex: idx, coverage: .wholeBlock))
            }
        }
        return result
    }

    private func resolveSingleBlockSegments(
        block: Block,
        blockIndex: Int,
        start: BlockTextPosition,
        end: BlockTextPosition
    ) -> [ResolvedAnchorSegment] {
        switch block.kind {
        case .equation, .code:
            return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]

        case .figure(let fig):
            if fig.caption.isEmpty {
                return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]
            }
            let norm = clampInlineRange(in: fig.caption, startInline: start.position.inline, startOffset: start.position.offset, endInline: end.position.inline, endOffset: end.position.offset)
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .textRange(item: nil, row: nil, column: nil, startInline: norm.0, startOffset: norm.1, endInline: norm.2, endOffset: norm.3)
            )]

        case .heading(_, let number, let text):
            let title = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            let norm = clampInlineRange(in: [.text(title)], startInline: 0, startOffset: start.position.offset, endInline: 0, endOffset: end.position.offset)
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .textRange(item: nil, row: nil, column: nil, startInline: norm.0, startOffset: norm.1, endInline: norm.2, endOffset: norm.3)
            )]

        case .paragraph(let inlines), .reference(_, let inlines):
            let norm = clampInlineRange(in: inlines, startInline: start.position.inline, startOffset: start.position.offset, endInline: end.position.inline, endOffset: end.position.offset)
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .textRange(item: nil, row: nil, column: nil, startInline: norm.0, startOffset: norm.1, endInline: norm.2, endOffset: norm.3)
            )]

        case .list(_, let items):
            guard !items.isEmpty else { return [] }
            let sItem = max(0, min(start.position.item ?? 0, items.count - 1))
            let eItem = max(sItem, min(end.position.item ?? (items.count - 1), items.count - 1))
            var segs: [ResolvedAnchorSegment] = []
            for itemIdx in sItem...eItem {
                let inlines = items[itemIdx]
                guard !inlines.isEmpty else { continue }
                let sInl = (itemIdx == sItem) ? start.position.inline : 0
                let sOff = (itemIdx == sItem) ? start.position.offset : 0
                let eInl = (itemIdx == eItem) ? end.position.inline : inlines.count - 1
                let eOff = (itemIdx == eItem) ? end.position.offset : inlines.last!.displayText.count
                let norm = clampInlineRange(in: inlines, startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)
                segs.append(ResolvedAnchorSegment(
                    blockID: block.id,
                    blockIndex: blockIndex,
                    coverage: .textRange(item: itemIdx, row: nil, column: nil, startInline: norm.0, startOffset: norm.1, endInline: norm.2, endOffset: norm.3)
                ))
            }
            return segs

        case .table(let table):
            if let r1 = start.position.row {
                let grid = TableGrid(table: table)
                let r2 = end.position.row ?? r1
                let c1 = start.column ?? 0
                let c2 = end.column ?? max(0, grid.columnCount - 1)
                if r1 == r2, c1 == c2, let slot = grid.slot(atGridRow: r1, column: c1) {
                    let norm = clampInlineRange(
                        in: slot.cell.content,
                        startInline: start.position.inline,
                        startOffset: start.position.offset,
                        endInline: end.position.inline,
                        endOffset: end.position.offset
                    )
                    return [ResolvedAnchorSegment(
                        blockID: block.id,
                        blockIndex: blockIndex,
                        coverage: .textRange(item: nil, row: r1, column: c1, startInline: norm.0, startOffset: norm.1, endInline: norm.2, endOffset: norm.3)
                    )]
                }
                return [ResolvedAnchorSegment(
                    blockID: block.id,
                    blockIndex: blockIndex,
                    coverage: .tableRegion(TableCellRange(startRow: r1, endRow: r2, startColumn: c1, endColumn: c2))
                )]
            } else {
                let norm = clampInlineRange(in: table.caption, startInline: start.position.inline, startOffset: start.position.offset, endInline: end.position.inline, endOffset: end.position.offset)
                return [ResolvedAnchorSegment(
                    blockID: block.id,
                    blockIndex: blockIndex,
                    coverage: .textRange(item: nil, row: nil, column: nil, startInline: norm.0, startOffset: norm.1, endInline: norm.2, endOffset: norm.3)
                )]
            }
        }
    }

    private func resolveTailOfBlock(block: Block, blockIndex: Int, from start: BlockTextPosition) -> [ResolvedAnchorSegment] {
        switch block.kind {
        case .equation, .code, .figure:
            return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]
        case .heading(_, let number, let text):
            let title = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            if start.position.offset == 0 {
                return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]
            }
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .textRange(item: nil, row: nil, column: nil, startInline: 0, startOffset: start.position.offset, endInline: 0, endOffset: title.count)
            )]
        case .paragraph(let inlines), .reference(_, let inlines):
            guard !inlines.isEmpty else { return [] }
            let endPos = BlockTextPosition(blockID: block.id, inline: inlines.count - 1, offset: inlines.last!.displayText.count)
            return resolveSingleBlockSegments(block: block, blockIndex: blockIndex, start: start, end: endPos)
        case .list(_, let items):
            guard !items.isEmpty else { return [] }
            let lastItem = items.count - 1
            let lastInlines = items[lastItem]
            let endPos = BlockTextPosition(
                blockID: block.id,
                item: lastItem,
                inline: max(0, lastInlines.count - 1),
                offset: lastInlines.last?.displayText.count ?? 0
            )
            return resolveSingleBlockSegments(block: block, blockIndex: blockIndex, start: start, end: endPos)
        case .table(let table):
            let grid = TableGrid(table: table)
            let startRow = start.position.row ?? 0
            let startCol = start.column ?? 0
            if startRow == 0 && startCol == 0 {
                return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]
            }
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .tableRegion(TableCellRange(
                    startRow: startRow,
                    endRow: max(0, grid.rowCount - 1),
                    startColumn: startCol,
                    endColumn: max(0, grid.columnCount - 1)
                ))
            )]
        }
    }

    private func resolveHeadOfBlock(block: Block, blockIndex: Int, to end: BlockTextPosition) -> [ResolvedAnchorSegment] {
        switch block.kind {
        case .equation, .code, .figure:
            return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]
        case .heading(_, let number, let text):
            let title = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            if end.position.offset >= title.count {
                return [ResolvedAnchorSegment(blockID: block.id, blockIndex: blockIndex, coverage: .wholeBlock)]
            }
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .textRange(item: nil, row: nil, column: nil, startInline: 0, startOffset: 0, endInline: 0, endOffset: end.position.offset)
            )]
        case .paragraph, .reference:
            let startPos = BlockTextPosition(blockID: block.id, inline: 0, offset: 0)
            return resolveSingleBlockSegments(block: block, blockIndex: blockIndex, start: startPos, end: end)
        case .list:
            let startPos = BlockTextPosition(blockID: block.id, item: 0, inline: 0, offset: 0)
            return resolveSingleBlockSegments(block: block, blockIndex: blockIndex, start: startPos, end: end)
        case .table(let table):
            let grid = TableGrid(table: table)
            let endRow = end.position.row ?? max(0, grid.rowCount - 1)
            let endCol = end.column ?? max(0, grid.columnCount - 1)
            return [ResolvedAnchorSegment(
                blockID: block.id,
                blockIndex: blockIndex,
                coverage: .tableRegion(TableCellRange(startRow: 0, endRow: endRow, startColumn: 0, endColumn: endCol))
            )]
        }
    }

    private func clampInlineRange(
        in inlines: [Inline],
        startInline: Int,
        startOffset: Int,
        endInline: Int,
        endOffset: Int
    ) -> (Int, Int, Int, Int) {
        guard !inlines.isEmpty else { return (0, 0, 0, 0) }
        let sInl = max(0, min(startInline, inlines.count - 1))
        let eInl = max(sInl, min(endInline, inlines.count - 1))
        var sOff = max(0, min(startOffset, inlines[sInl].displayText.count))
        var eOff = max(0, min(endOffset, inlines[eInl].displayText.count))

        // Enforce atomic inline math boundaries
        if case .math = inlines[sInl], sOff > 0 && sOff < inlines[sInl].displayText.count {
            sOff = 0
        }
        if case .math = inlines[eInl], eOff > 0 && eOff < inlines[eInl].displayText.count {
            eOff = inlines[eInl].displayText.count
        }
        if sInl == eInl && sOff > eOff {
            swap(&sOff, &eOff)
        }
        return (sInl, sOff, eInl, eOff)
    }

    // MARK: - Re-anchoring with W3C TextQuoteSelector + Fuzzy Fallback

    /// Re-attaches this anchor to a newly imported or updated `Paper` using block IDs,
    /// W3C exact quote + prefix/suffix context, and trigram/edit-distance fuzzy fallback.
    public func reattach(to newPaper: Paper) -> AnchorReattachmentResult {
        let map = PaperTextMap(paper: newPaper)

        // 1. Fast path: original block IDs still exist and exact text matches
        if let lo = map.blockIndexByID[start.blockID],
           let hi = map.blockIndexByID[end.blockID],
           lo <= hi {
            if wholeBlock, lo == hi {
                if let candidate = AnnotationAnchor.makeWholeBlock(blockID: start.blockID, in: newPaper),
                   Self.quotesMatchLoosely(candidate.textQuote.exact, textQuote.exact) {
                    return AnchorReattachmentResult(anchor: candidate, confidence: .exactPosition)
                }
            } else if let tableRegion, lo == hi,
                      let candidate = AnnotationAnchor.makeTableRegion(blockID: start.blockID, region: tableRegion, in: newPaper),
                      Self.quotesMatchLoosely(candidate.textQuote.exact, textQuote.exact) {
                return AnchorReattachmentResult(anchor: candidate, confidence: .exactPosition)
            } else if let startOff = map.globalCharOffset(for: start, isEnd: false),
                      let endOff = map.globalCharOffset(for: end, isEnd: true),
                      startOff < endOff {
                let candidateText = String(map.chars[startOff..<endOff])
                if Self.quotesMatchLoosely(candidateText, textQuote.exact),
                   let refreshed = map.anchor(forGlobalRange: startOff..<endOff) {
                    return AnchorReattachmentResult(anchor: refreshed, confidence: .exactPosition)
                }
            }
        }

        let needle = textQuote.exact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty, !map.fullText.isEmpty else {
            return AnchorReattachmentResult(anchor: self, confidence: .orphaned)
        }

        // 2. Exact quote search (with 32-char prefix/suffix disambiguation)
        let exactRanges = Self.findExactRanges(of: textQuote.exact, in: map.fullText)
        if !exactRanges.isEmpty {
            if let bestCharRange = bestScoredCharRange(from: exactRanges, in: map),
               let anchored = map.anchor(forGlobalRange: bestCharRange) {
                return AnchorReattachmentResult(anchor: anchored, confidence: .exactQuote)
            }
        }

        // 3. Whitespace/case/diacritic-normalized exact search
        if let normMatch = Self.findNormalizedMatch(of: needle, in: map, prefix: textQuote.prefix, suffix: textQuote.suffix, sectionHint: sectionHint),
           let anchored = map.anchor(forGlobalRange: normMatch) {
            return AnchorReattachmentResult(anchor: anchored, confidence: .exactQuote)
        }

        // 4. Fuzzy trigram + Levenshtein fallback
        if let fuzzy = Self.findFuzzyMatch(of: needle, in: map, prefix: textQuote.prefix, suffix: textQuote.suffix, sectionHint: sectionHint),
           let anchored = map.anchor(forGlobalRange: fuzzy.range) {
            return AnchorReattachmentResult(anchor: anchored, confidence: .fuzzyQuote(score: fuzzy.score))
        }

        return AnchorReattachmentResult(anchor: self, confidence: .orphaned)
    }

    private func bestScoredCharRange(from stringRanges: [Range<String.Index>], in map: PaperTextMap) -> Range<Int>? {
        var best: (range: Range<Int>, score: Double)?
        for strRange in stringRanges {
            let lo = map.fullText.distance(from: map.fullText.startIndex, to: strRange.lowerBound)
            let hi = map.fullText.distance(from: map.fullText.startIndex, to: strRange.upperBound)
            let candidateRange = lo..<hi
            let score = Self.contextScore(
                charRange: candidateRange,
                in: map,
                prefix: textQuote.prefix,
                suffix: textQuote.suffix,
                sectionHint: sectionHint
            )
            if best == nil || score > best!.score {
                best = (candidateRange, score)
            }
        }
        return best?.range
    }

    private static func quotesMatchLoosely(_ a: String, _ b: String) -> Bool {
        normalizeSpaces(a) == normalizeSpaces(b)
    }

    private static func normalizeSpaces(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func findExactRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        guard !needle.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, options: [], range: searchStart..<haystack.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        return ranges
    }

    private static func contextScore(
        charRange: Range<Int>,
        in map: PaperTextMap,
        prefix: String,
        suffix: String,
        sectionHint: String?
    ) -> Double {
        let prefixLo = max(0, charRange.lowerBound - TextQuoteSelector.contextLength)
        let actualPrefix = String(map.chars[prefixLo..<charRange.lowerBound])
        let suffixHi = min(map.chars.count, charRange.upperBound + TextQuoteSelector.contextLength)
        let actualSuffix = String(map.chars[charRange.upperBound..<suffixHi])

        let pScore = commonSuffixRatio(actualPrefix, prefix)
        let sScore = commonPrefixRatio(actualSuffix, suffix)

        var sectionBonus = 0.0
        if let sectionHint,
           let seg = map.segments.first(where: { $0.charEnd > charRange.lowerBound && $0.charStart < charRange.upperBound }),
           let candidateSection = map.sectionTitleByBlockID[seg.blockID],
           candidateSection.caseInsensitiveCompare(sectionHint) == .orderedSame {
            sectionBonus = 0.15
        }

        return (pScore + sScore) * 0.5 + sectionBonus
    }

    private static func commonSuffixRatio(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty && !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1.0 : 0.0 }
        let ca = Array(a.reversed())
        let cb = Array(b.reversed())
        var matched = 0
        for (x, y) in zip(ca, cb) {
            if x == y { matched += 1 } else { break }
        }
        return Double(matched) / Double(max(a.count, b.count))
    }

    private static func commonPrefixRatio(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty && !b.isEmpty else { return a.isEmpty && b.isEmpty ? 1.0 : 0.0 }
        var matched = 0
        for (x, y) in zip(a, b) {
            if x == y { matched += 1 } else { break }
        }
        return Double(matched) / Double(max(a.count, b.count))
    }

    private static func buildNormalizedMap(for chars: [Character]) -> (normalized: [Character], origIndices: [Int]) {
        var norm: [Character] = []
        var mapIdx: [Int] = []
        var lastWasSpace = true

        for (i, ch) in chars.enumerated() {
            if ch.isWhitespace || ch.isNewline {
                if !lastWasSpace {
                    norm.append(" ")
                    mapIdx.append(i)
                    lastWasSpace = true
                }
            } else {
                let folded = String(ch).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                for fch in folded {
                    norm.append(fch)
                    mapIdx.append(i)
                }
                lastWasSpace = false
            }
        }
        if norm.last == " " {
            norm.removeLast()
            mapIdx.removeLast()
        }
        return (norm, mapIdx)
    }

    private static func findNormalizedMatch(
        of needle: String,
        in map: PaperTextMap,
        prefix: String,
        suffix: String,
        sectionHint: String?
    ) -> Range<Int>? {
        let needleNorm = buildNormalizedMap(for: Array(needle)).normalized
        guard !needleNorm.isEmpty else { return nil }
        let hayNorm = buildNormalizedMap(for: map.chars)
        guard hayNorm.normalized.count >= needleNorm.count else { return nil }

        let hayStr = String(hayNorm.normalized)
        let needleStr = String(needleNorm)
        var candidates: [Range<Int>] = []
        var searchStart = hayStr.startIndex
        while searchStart < hayStr.endIndex,
              let range = hayStr.range(of: needleStr, options: [], range: searchStart..<hayStr.endIndex) {
            let nLo = hayStr.distance(from: hayStr.startIndex, to: range.lowerBound)
            let nHi = hayStr.distance(from: hayStr.startIndex, to: range.upperBound)
            let origLo = hayNorm.origIndices[nLo]
            let origHi = (nHi < hayNorm.origIndices.count) ? hayNorm.origIndices[nHi] : map.chars.count
            if origLo < origHi {
                candidates.append(origLo..<origHi)
            }
            searchStart = range.upperBound
        }

        return candidates.max { lhs, rhs in
            contextScore(charRange: lhs, in: map, prefix: prefix, suffix: suffix, sectionHint: sectionHint)
                < contextScore(charRange: rhs, in: map, prefix: prefix, suffix: suffix, sectionHint: sectionHint)
        }
    }

    private static func findFuzzyMatch(
        of needle: String,
        in map: PaperTextMap,
        prefix: String,
        suffix: String,
        sectionHint: String?
    ) -> (range: Range<Int>, score: Double)? {
        let needleNormChars = buildNormalizedMap(for: Array(needle)).normalized
        let hay = buildNormalizedMap(for: map.chars)
        guard needleNormChars.count >= 4, hay.normalized.count >= 4 else { return nil }

        let nCount = needleNormChars.count
        let gramSize = min(4, nCount)
        var needleGrams: Set<String> = []
        for i in 0...(nCount - gramSize) {
            needleGrams.insert(String(needleNormChars[i..<(i + gramSize)]))
        }
        guard !needleGrams.isEmpty else { return nil }

        // Index haystack n-grams to find candidate start offsets
        var hitCountsByBucket: [Int: Int] = [:]
        let bucketStride = max(8, nCount / 3)
        for i in 0...(hay.normalized.count - gramSize) {
            let gram = String(hay.normalized[i..<(i + gramSize)])
            if needleGrams.contains(gram) {
                let bucket = i / bucketStride
                hitCountsByBucket[bucket, default: 0] += 1
            }
        }

        let topBuckets = hitCountsByBucket
            .sorted { $0.value > $1.value }
            .prefix(12)
            .map(\.key)

        guard !topBuckets.isEmpty else { return nil }

        var bestResult: (range: Range<Int>, score: Double)?
        let slack = max(4, nCount / 5)

        for bucket in topBuckets {
            let approxStart = max(0, bucket * bucketStride - nCount / 2)
            let windowLo = max(0, approxStart)
            let windowHi = min(hay.normalized.count, windowLo + nCount + slack * 2)
            guard windowHi - windowLo >= max(3, nCount / 2) else { continue }

            // Refine window start/end with local search around word boundaries
            var bestLocal: (nLo: Int, nHi: Int, sim: Double)?
            let step = max(1, min(4, slack))
            var candLo = windowLo
            while candLo <= min(hay.normalized.count - 1, windowLo + nCount / 2 + slack) {
                // Snap candLo to word boundary if possible
                if candLo > 0 && hay.normalized[candLo - 1] != " " && hay.normalized[candLo] != " " {
                    candLo += 1
                    continue
                }
                let targetHi = min(hay.normalized.count, candLo + nCount)
                for delta in stride(from: -slack, through: slack, by: max(1, slack / 2)) {
                    var candHi = max(candLo + 3, min(hay.normalized.count, targetHi + delta))
                    while candHi < hay.normalized.count && hay.normalized[candHi] != " " && candHi - candLo < nCount + slack {
                        candHi += 1
                    }
                    let slice = Array(hay.normalized[candLo..<candHi])
                    let sim = normalizedLevenshteinSimilarity(needleNormChars, slice)
                    if sim >= 0.70, bestLocal == nil || sim > bestLocal!.sim {
                        bestLocal = (candLo, candHi, sim)
                    }
                }
                candLo += step
            }

            if let local = bestLocal {
                let origLo = hay.origIndices[local.nLo]
                let origHi = (local.nHi < hay.origIndices.count) ? hay.origIndices[local.nHi] : map.chars.count
                // Trim leading whitespace from origLo
                var trimmedLo = origLo
                while trimmedLo < origHi && map.chars[trimmedLo].isWhitespace {
                    trimmedLo += 1
                }
                guard trimmedLo < origHi else { continue }
                let ctx = contextScore(
                    charRange: trimmedLo..<origHi,
                    in: map,
                    prefix: prefix,
                    suffix: suffix,
                    sectionHint: sectionHint
                )
                let combined = local.sim * 0.85 + ctx * 0.15
                if bestResult == nil || combined > bestResult!.score {
                    bestResult = (trimmedLo..<origHi, local.sim)
                }
            }
        }

        return bestResult
    }

    private static func normalizedLevenshteinSimilarity(_ a: [Character], _ b: [Character]) -> Double {
        let m = a.count
        let n = b.count
        if m == 0 && n == 0 { return 1.0 }
        let maxLen = max(m, n)
        if abs(m - n) > Int(Double(maxLen) * 0.40) + 2 {
            return 0.0
        }

        // Banded Levenshtein for speed
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            let ai = a[i - 1]
            for j in 1...n {
                let cost = (ai == b[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[n]
        return max(0.0, 1.0 - Double(dist) / Double(maxLen))
    }
}
