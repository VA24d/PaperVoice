import Foundation
import PaperModel

/// Exports a paper's highlights and notes to structured Markdown with section headings,
/// `$LaTeX$` formulas, and readable table cell text.
public enum MarkdownExporter {

    public static func export(paper: Paper, annotations allAnnotations: [Annotation]) -> String {
        let issues = allAnnotations.filter(\.isIssue)
        let annotations = allAnnotations.filter { !$0.isIssue }
        let ordered = paper.inReadingOrder()
        let blockIndexByID = Dictionary(uniqueKeysWithValues: ordered.blocks.enumerated().map { ($1.id, $0) })

        // Map each block index to its nearest preceding section heading
        var sectionHeadingByBlockIndex: [Int: String] = [:]
        var currentHeading = "Overview"
        for (idx, block) in ordered.blocks.enumerated() {
            if case .heading(_, let number, let text) = block.kind {
                let title = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                if !title.isEmpty {
                    currentHeading = title
                }
            }
            sectionHeadingByBlockIndex[idx] = currentHeading
        }

        let sorted = annotations.sorted { lhs, rhs in
            let lIdx = blockIndexByID[lhs.anchor.start.blockID] ?? Int.max
            let rIdx = blockIndexByID[rhs.anchor.start.blockID] ?? Int.max
            if lIdx != rIdx { return lIdx < rIdx }
            let lItem = lhs.anchor.start.position.item ?? -1
            let rItem = rhs.anchor.start.position.item ?? -1
            if lItem != rItem { return lItem < rItem }
            let lRow = lhs.anchor.start.position.row ?? -1
            let rRow = rhs.anchor.start.position.row ?? -1
            if lRow != rRow { return lRow < rRow }
            if lhs.anchor.start.position.inline != rhs.anchor.start.position.inline {
                return lhs.anchor.start.position.inline < rhs.anchor.start.position.inline
            }
            if lhs.anchor.start.position.offset != rhs.anchor.start.position.offset {
                return lhs.anchor.start.position.offset < rhs.anchor.start.position.offset
            }
            return lhs.createdAt < rhs.createdAt
        }

        var lines: [String] = []
        lines.append("# \(paper.title)")
        if !paper.authors.isEmpty {
            lines.append("*\(paper.authors.joined(separator: ", "))*")
        }
        if let arxivID = paper.arxivID, !arxivID.isEmpty {
            lines.append("arXiv:\(arxivID)")
        }
        if let date = paper.documentDate {
            lines.append(date.labelledText)
        }
        lines.append("")

        if !issues.isEmpty {
            lines.append("## Issues to Fix")
            lines.append("")
            lines.append(contentsOf: issueChecklistLines(paper: paper, issues: issues))
            lines.append("")
        }

        if sorted.isEmpty {
            if issues.isEmpty { lines.append("_No highlights or notes._") }
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        }

        var lastSection: String?
        for annotation in sorted {
            let blockIdx = blockIndexByID[annotation.anchor.start.blockID]
            let sectionTitle = blockIdx.flatMap { sectionHeadingByBlockIndex[$0] }
                ?? annotation.anchor.sectionHint
                ?? "Notes"

            if sectionTitle != lastSection {
                lines.append("## \(sectionTitle)")
                lines.append("")
                lastSection = sectionTitle
            }

            let excerpt = renderMarkdownExcerpt(for: annotation.anchor, in: ordered)
            let kindLabel = annotation.kind.displayName
            var metaParts = ["**\(kindLabel)**"]
            if !annotation.tags.isEmpty {
                metaParts.append(annotation.tags.map { "#\($0)" }.joined(separator: " "))
            }
            lines.append("- \(metaParts.joined(separator: " · "))")

            if !excerpt.isEmpty {
                for excerptLine in excerpt.components(separatedBy: "\n") {
                    lines.append("  > \(excerptLine)")
                }
            }

            if let note = annotation.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                lines.append("")
                for noteLine in note.components(separatedBy: "\n") {
                    lines.append("  \(noteLine)")
                }
            }

            if let drawingData = annotation.drawingData, !drawingData.isEmpty {
                lines.append("")
                lines.append("  _[Handwritten Pencil note attached]_")
            }

            lines.append("")
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    // MARK: - Issues Checklist

    /// Issues in reading order as a Markdown checklist: `- [ ] §3.2, p. 5: “excerpt…” — note`.
    /// Resolved issues are `- [x]`; pass `includeResolved: false` to list only open ones.
    public static func issuesChecklist(
        paper: Paper,
        annotations: [Annotation],
        includeResolved: Bool = true
    ) -> String {
        let issues = annotations.filter { $0.isIssue && (includeResolved || $0.isOpenIssue) }
        return issueChecklistLines(paper: paper, issues: issues).joined(separator: "\n")
    }

    private static func issueChecklistLines(paper: Paper, issues: [Annotation]) -> [String] {
        let ordered = paper.inReadingOrder()
        let blockIndexByID = Dictionary(uniqueKeysWithValues: ordered.blocks.enumerated().map { ($1.id, $0) })

        var sectionLabelByBlockIndex: [Int: String] = [:]
        var current: String?
        for (idx, block) in ordered.blocks.enumerated() {
            if case .heading(_, let number, let text) = block.kind {
                if let number, !number.isEmpty {
                    current = "§\(number)"
                } else if !text.isEmpty {
                    current = text
                }
            }
            sectionLabelByBlockIndex[idx] = current
        }

        func order(_ a: Annotation) -> (Int, Int, Int, Int, Int) {
            let start = a.anchor.start
            return (
                blockIndexByID[start.blockID] ?? Int.max,
                start.position.item ?? -1,
                start.position.row ?? -1,
                start.position.inline,
                start.position.offset
            )
        }
        let sorted = issues.sorted { lhs, rhs in
            let l = order(lhs), r = order(rhs)
            if l != r { return l < r }
            return lhs.createdAt < rhs.createdAt
        }

        return sorted.map { annotation in
            let blockIdx = blockIndexByID[annotation.anchor.start.blockID]
            var place: [String] = []
            if let label = blockIdx.flatMap({ sectionLabelByBlockIndex[$0] }) ?? annotation.anchor.sectionHint {
                place.append(label)
            }
            if let blockIdx, let page = ordered.blocks[blockIdx].pageIndex {
                place.append("p. \(page + 1)")
            }
            var line = annotation.isResolvedIssue ? "- [x] " : "- [ ] "
            if !place.isEmpty { line += place.joined(separator: ", ") + ": " }
            var excerpt = annotation.anchor.textQuote.exact
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if excerpt.count > 140 { excerpt = String(excerpt.prefix(140)).trimmingCharacters(in: .whitespaces) + "…" }
            line += "“\(excerpt)”"
            if let note = annotation.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                line += " — " + note.components(separatedBy: .newlines).joined(separator: " ")
            }
            return line
        }
    }

    // MARK: - Excerpt Rendering ($LaTeX$ + Table Text)

    public static func renderMarkdownExcerpt(for anchor: AnnotationAnchor, in paper: Paper) -> String {
        let ordered = paper.inReadingOrder()
        let segments = anchor.resolvedSegments(in: ordered)
        guard !segments.isEmpty else {
            return anchor.textQuote.exact
        }

        var renderedParts: [String] = []
        for seg in segments {
            guard ordered.blocks.indices.contains(seg.blockIndex) else { continue }
            let block = ordered.blocks[seg.blockIndex]
            let part = renderSegment(seg, block: block)
            if !part.isEmpty {
                renderedParts.append(part)
            }
        }

        let joined = renderedParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? anchor.textQuote.exact : joined
    }

    private static func renderSegment(_ segment: ResolvedAnchorSegment, block: Block) -> String {
        switch segment.coverage {
        case .wholeBlock:
            return renderWholeBlockMarkdown(block)

        case .tableRegion(let region):
            guard case .table(let table) = block.kind else { return "" }
            return renderTableRegionMarkdown(table: table, region: region)

        case .textRange(let item, let row, let column, let sInl, let sOff, let eInl, let eOff):
            switch block.kind {
            case .heading(_, let number, let text):
                let title = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                return sliceInlinesMarkdown([.text(title)], startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)

            case .paragraph(let inlines), .reference(_, let inlines):
                return sliceInlinesMarkdown(inlines, startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)

            case .list(let ordered, let items):
                guard let item, items.indices.contains(item) else { return "" }
                let text = sliceInlinesMarkdown(items[item], startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)
                let prefix = ordered ? "\(item + 1). " : "- "
                return text.isEmpty ? "" : prefix + text

            case .figure(let fig):
                return sliceInlinesMarkdown(fig.caption, startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)

            case .table(let table):
                if let row, let column {
                    let grid = TableGrid(table: table)
                    if let slot = grid.slot(atGridRow: row, column: column) {
                        return sliceInlinesMarkdown(slot.cell.content, startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)
                    }
                    return ""
                } else {
                    return sliceInlinesMarkdown(table.caption, startInline: sInl, startOffset: sOff, endInline: eInl, endOffset: eOff)
                }

            case .equation, .code:
                return renderWholeBlockMarkdown(block)
            }
        }
    }

    private static func renderWholeBlockMarkdown(_ block: Block) -> String {
        switch block.kind {
        case .heading(_, let number, let text):
            return [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        case .paragraph(let inlines):
            return inlinesToMarkdown(inlines)
        case .list(let ordered, let items):
            return items.enumerated().map { idx, item in
                let prefix = ordered ? "\(idx + 1). " : "- "
                return prefix + inlinesToMarkdown(item)
            }.joined(separator: "\n")
        case .equation(let eq):
            if let latex = eq.latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
                if let num = eq.number, !num.isEmpty {
                    return "$$\n\(latex)\n$$ \(num)"
                }
                return "$$\n\(latex)\n$$"
            }
            return [eq.rawText, eq.number].compactMap { $0 }.joined(separator: " ")
        case .table(let table):
            let grid = TableGrid(table: table)
            var out: [String] = []
            let cap = inlinesToMarkdown(table.caption)
            if !cap.isEmpty || table.label != nil {
                out.append([table.label, cap.isEmpty ? nil : cap].compactMap { $0 }.joined(separator: ": "))
            }
            if grid.rowCount > 0 && grid.columnCount > 0 {
                let region = TableCellRange(startRow: 0, endRow: grid.rowCount - 1, startColumn: 0, endColumn: grid.columnCount - 1)
                out.append(renderTableRegionMarkdown(table: table, region: region))
            }
            return out.filter { !$0.isEmpty }.joined(separator: "\n")
        case .figure(let fig):
            let cap = inlinesToMarkdown(fig.caption)
            return [fig.label, cap.isEmpty ? nil : cap].compactMap { $0 }.joined(separator: ": ")
        case .code(let caption, let text):
            let cap = caption.map { inlinesToMarkdown($0) } ?? ""
            let fenced = "```\n\(text)\n```"
            return cap.isEmpty ? fenced : "\(cap)\n\(fenced)"
        case .reference(let label, let content):
            let body = inlinesToMarkdown(content)
            return [label, body].compactMap { $0 }.joined(separator: " ")
        }
    }

    private static func renderTableRegionMarkdown(table: Table, region: TableCellRange) -> String {
        let grid = TableGrid(table: table)
        let slots = grid.slots(in: region)
        guard !slots.isEmpty else { return "" }

        var byRow: [Int: [TableGrid.CellSlot]] = [:]
        for slot in slots {
            byRow[slot.gridRow, default: []].append(slot)
        }

        let sortedRows = byRow.keys.sorted()
        return sortedRows.map { r in
            let rowCells = (byRow[r] ?? []).sorted { $0.gridColumn < $1.gridColumn }
            let texts = rowCells.map { inlinesToMarkdown($0.cell.content).trimmingCharacters(in: .whitespacesAndNewlines) }
            if texts.count == 1 {
                return texts[0]
            }
            return "| " + texts.joined(separator: " | ") + " |"
        }.joined(separator: "\n")
    }

    private static func inlinesToMarkdown(_ inlines: [Inline]) -> String {
        guard !inlines.isEmpty else { return "" }
        return sliceInlinesMarkdown(
            inlines,
            startInline: 0,
            startOffset: 0,
            endInline: inlines.count - 1,
            endOffset: inlines.last!.displayText.count
        )
    }

    private static func sliceInlinesMarkdown(
        _ inlines: [Inline],
        startInline: Int,
        startOffset: Int,
        endInline: Int,
        endOffset: Int
    ) -> String {
        guard !inlines.isEmpty else { return "" }
        let sInl = max(0, min(startInline, inlines.count - 1))
        let eInl = max(sInl, min(endInline, inlines.count - 1))
        var out = ""

        for idx in sInl...eInl {
            let inline = inlines[idx]
            let display = inline.displayText
            let chars = Array(display)
            let lo = (idx == sInl) ? max(0, min(startOffset, chars.count)) : 0
            let hi = (idx == eInl) ? max(lo, min(endOffset, chars.count)) : chars.count
            guard lo < hi else { continue }

            switch inline {
            case .math(let latex, let fallback):
                if let latex = latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
                    out += "$\(latex)$"
                } else {
                    out += fallback
                }
            case .text(_, let style):
                let slice = String(chars[lo..<hi])
                if style.contains(.monospace) {
                    out += "`\(slice)`"
                } else if style.contains(.bold) && style.contains(.italic) {
                    out += "***\(slice)***"
                } else if style.contains(.bold) {
                    out += "**\(slice)**"
                } else if style.contains(.italic) {
                    out += "*\(slice)*"
                } else {
                    out += slice
                }
            case .link(let text, let url):
                if lo == 0 && hi == chars.count {
                    out += "[\(text)](\(url))"
                } else {
                    out += String(chars[lo..<hi])
                }
            case .citation, .crossRef, .footnoteRef:
                out += String(chars[lo..<hi])
            }
        }
        return out
    }
}
