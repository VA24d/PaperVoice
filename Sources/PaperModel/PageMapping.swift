import Foundation

/// Maps reader blocks to pages of the original PDF and back. Pure logic, so it can be tested without PDFKit.
public enum PDFPageMapping {
    /// True when at least one block carries a source page.
    public static func hasPageInfo(_ blocks: [Block]) -> Bool {
        blocks.contains { $0.pageIndex != nil }
    }

    /// Page of a block. When the block has none, the nearest earlier block's page is used, then the nearest later one.
    public static func pageIndex(
        forBlockID blockID: String,
        in blocks: [Block],
        inferred: [String: Int] = [:]
    ) -> Int? {
        guard let index = blocks.firstIndex(where: { $0.id == blockID }) else { return nil }
        func page(_ b: Block) -> Int? { b.pageIndex ?? inferred[b.id] }
        if let p = page(blocks[index]) { return p }
        for i in stride(from: index - 1, through: 0, by: -1) { if let p = page(blocks[i]) { return p } }
        for i in (index + 1)..<max(index + 1, blocks.count) { if let p = page(blocks[i]) { return p } }
        return nil
    }

    /// First block that starts on `page`. If no block starts there (a page of one long figure, say),
    /// the first block on a later page is used, then the last block on an earlier page.
    public static func firstBlockID(
        onPage page: Int,
        in blocks: [Block],
        inferred: [String: Int] = [:]
    ) -> String? {
        var firstAfter: (page: Int, id: String)?
        var lastBefore: String?
        for b in blocks {
            guard let p = b.pageIndex ?? inferred[b.id] else { continue }
            if p == page { return b.id }
            if p > page {
                if firstAfter == nil || p < firstAfter!.page { firstAfter = (p, b.id) }
            } else {
                lastBefore = b.id
            }
        }
        return firstAfter?.id ?? lastBefore
    }

    /// The first few words of a block's visible text, for searching the PDF text layer.
    public static func searchSnippet(for block: Block, words: Int = 8) -> String? {
        let text: String
        switch block.kind {
        case .heading(_, _, let t): text = t
        case .paragraph(let inlines): text = plain(inlines)
        case .list(_, let items): text = items.first.map(plain) ?? ""
        default: return nil
        }
        let ws = text.split(whereSeparator: { $0.isWhitespace }).prefix(words)
        guard ws.count >= 2 || (ws.first?.count ?? 0) >= 6 else { return nil }
        return ws.joined(separator: " ")
    }

    /// Assigns pages to blocks from the PDF's own text, for papers imported before blocks carried a page.
    /// Blocks are in reading order, so the search cursor only moves forward.
    public static func inferPageIndices(blocks: [Block], pageTexts: [String]) -> [String: Int] {
        let pages = pageTexts.map(normalize)
        var result: [String: Int] = [:]
        var cursor = 0
        for b in blocks {
            if let p = b.pageIndex { cursor = max(cursor, p); continue }
            guard let snippet = searchSnippet(for: b).map(normalize), !snippet.isEmpty else { continue }
            var p = cursor
            while p < pages.count {
                if pages[p].contains(snippet) { result[b.id] = p; cursor = p; break }
                p += 1
            }
        }
        return result
    }

    private static func plain(_ inlines: [Inline]) -> String {
        inlines.map { i -> String in
            switch i {
            case .text(let s, _): s
            case .math(_, let f): f
            case .citation: ""
            case .crossRef(let d, _): d
            case .footnoteRef: ""
            case .link(let t, _): t
            }
        }.joined()
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "\u{00AD}", with: "")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
