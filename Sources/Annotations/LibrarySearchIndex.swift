import Foundation
import PaperModel
import SpeechScript
import SQLite3

/// Source of a library-wide search hit.
public enum LibraryHitSource: String, Codable, Sendable, Hashable {
    case metadata
    case content
    case note
}

/// One search match returned by `LibrarySearchIndex`.
public struct LibrarySearchHit: Sendable, Identifiable, Equatable {
    public let id: String
    public let paperID: UUID
    public let paperTitle: String
    public let authors: [String]
    public let blockID: String?
    public let annotationID: UUID?
    public let source: LibraryHitSource
    public let snippet: String
    public let snippetMatchRange: Range<Int>?
    public let rank: Double
}

public enum LibrarySearchError: Error, Sendable {
    case openDatabaseFailed(String)
    case sqlFailed(String)
}

private final class SQLiteConnection: @unchecked Sendable {
    let db: OpaquePointer

    init(db: OpaquePointer) {
        self.db = db
    }

    deinit {
        sqlite3_close(db)
    }
}

/// Persistent SQLite FTS5 search index across all papers' text, formulas, abbreviations, and annotation notes.
/// Uses system `libsqlite3` (no third-party dependencies) and incremental per-paper change stamps for 400+ book libraries.
public actor LibrarySearchIndex {
    private let connection: SQLiteConnection
    private var db: OpaquePointer? { connection.db }
    public let databaseURL: URL

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let parent = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(databaseURL.path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw LibrarySearchError.openDatabaseFailed(msg)
        }
        self.connection = SQLiteConnection(db: handle)
        try Self.configureSchema(db: handle)
    }

    // MARK: - Schema Setup

    private static func configureSchema(db: OpaquePointer) throws {
        try exec(db: db, sql: "PRAGMA journal_mode = WAL;")
        try exec(db: db, sql: "PRAGMA synchronous = NORMAL;")
        try exec(db: db, sql: "PRAGMA temp_store = MEMORY;")

        try exec(db: db, sql: """
            CREATE TABLE IF NOT EXISTS index_meta (
                paper_id TEXT PRIMARY KEY,
                paper_stamp TEXT NOT NULL,
                notes_stamp TEXT NOT NULL,
                title TEXT NOT NULL,
                authors TEXT NOT NULL
            );
            """)

        // Prefer remove_diacritics 2; fall back cleanly on older SQLite builds.
        do {
            try exec(db: db, sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS library_fts USING fts5(
                    paper_id UNINDEXED,
                    block_id UNINDEXED,
                    annotation_id UNINDEXED,
                    source_kind UNINDEXED,
                    title,
                    authors,
                    body,
                    notes,
                    tokenize='unicode61 remove_diacritics 2'
                );
                """)
        } catch {
            try exec(db: db, sql: """
                CREATE VIRTUAL TABLE IF NOT EXISTS library_fts USING fts5(
                    paper_id UNINDEXED,
                    block_id UNINDEXED,
                    annotation_id UNINDEXED,
                    source_kind UNINDEXED,
                    title,
                    authors,
                    body,
                    notes,
                    tokenize='unicode61'
                );
                """)
        }
    }

    // MARK: - Incremental Indexing

    /// Incrementally updates the index for a single paper and its annotations.
    /// Skips work when neither paper content nor annotations changed since last index.
    @discardableResult
    public func indexPaper(_ paper: Paper, annotations: [Annotation] = []) throws -> Bool {
        guard let db else { return false }

        let paperIDStr = paper.id.uuidString
        let paperStamp = Self.computePaperStamp(paper)
        let notesStamp = Self.computeNotesStamp(annotations)
        let existing = try readMeta(db: db, paperID: paperIDStr)

        if let existing, existing.paperStamp == paperStamp, existing.notesStamp == notesStamp {
            return false
        }

        let authorsJoined = paper.authors.joined(separator: ", ")

        try Self.exec(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            if existing == nil || existing?.paperStamp != paperStamp {
                try deleteAllRows(db: db, paperID: paperIDStr)
                try insertPaperRows(db: db, paper: paper, authorsJoined: authorsJoined)
                try insertNoteRows(db: db, paperID: paperIDStr, paperTitle: paper.title, authorsJoined: authorsJoined, annotations: annotations)
            } else {
                // Only annotations changed — update just note rows!
                try deleteNoteRows(db: db, paperID: paperIDStr)
                try insertNoteRows(db: db, paperID: paperIDStr, paperTitle: paper.title, authorsJoined: authorsJoined, annotations: annotations)
            }

            try upsertMeta(
                db: db,
                paperID: paperIDStr,
                paperStamp: paperStamp,
                notesStamp: notesStamp,
                title: paper.title,
                authors: authorsJoined
            )
            try Self.exec(db: db, sql: "COMMIT;")
            return true
        } catch {
            try? Self.exec(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    /// Incrementally updates only the annotation notes/tags for an already-indexed paper.
    public func updateAnnotations(for paper: Paper, annotations: [Annotation]) throws {
        _ = try indexPaper(paper, annotations: annotations)
    }

    /// Synchronizes the full library incrementally, removing deleted papers and skipping unchanged ones.
    @discardableResult
    public func syncLibrary(
        papers: [Paper],
        annotationsByPaperID: [UUID: [Annotation]]
    ) throws -> (indexedCount: Int, removedCount: Int) {
        guard let db else { return (0, 0) }

        let existingIDs = try allIndexedPaperIDStrings(db: db)
        let activeIDs = Set(papers.map(\.id.uuidString))
        let toRemove = existingIDs.subtracting(activeIDs)

        var removedCount = 0
        if !toRemove.isEmpty {
            try Self.exec(db: db, sql: "BEGIN IMMEDIATE;")
            do {
                for idStr in toRemove {
                    try deleteAllRows(db: db, paperID: idStr)
                    try deleteMeta(db: db, paperID: idStr)
                    removedCount += 1
                }
                try Self.exec(db: db, sql: "COMMIT;")
            } catch {
                try? Self.exec(db: db, sql: "ROLLBACK;")
                throw error
            }
        }

        var indexedCount = 0
        for paper in papers {
            let notes = annotationsByPaperID[paper.id] ?? []
            if try indexPaper(paper, annotations: notes) {
                indexedCount += 1
            }
        }
        return (indexedCount, removedCount)
    }

    public func removePaper(id: UUID) throws {
        guard let db else { return }
        let idStr = id.uuidString
        try Self.exec(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            try deleteAllRows(db: db, paperID: idStr)
            try deleteMeta(db: db, paperID: idStr)
            try Self.exec(db: db, sql: "COMMIT;")
        } catch {
            try? Self.exec(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    public func indexedPaperIDs() throws -> Set<UUID> {
        guard let db else { return [] }
        return Set(try allIndexedPaperIDStrings(db: db).compactMap(UUID.init(uuidString:)))
    }

    // MARK: - Search

    public func search(query rawQuery: String, limit: Int = 100) throws -> [LibrarySearchHit] {
        guard let db else { return [] }
        guard let ftsQuery = Self.buildFTSQuery(from: rawQuery) else { return [] }

        let sql = """
            SELECT
                f.paper_id,
                f.block_id,
                f.annotation_id,
                f.source_kind,
                m.title,
                m.authors,
                snippet(library_fts, -1, '\u{0001}', '\u{0002}', '…', 16) AS snip,
                bm25(library_fts, 0.0, 0.0, 0.0, 0.0, 8.0, 4.0, 1.0, 3.0) AS score
            FROM library_fts f
            JOIN index_meta m ON m.paper_id = f.paper_id
            WHERE library_fts MATCH ?
            ORDER BY score ASC
            LIMIT ?;
            """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, ftsQuery, -1, sqliteTransient)
        sqlite3_bind_int(stmt, 2, Int32(max(1, limit)))

        var hits: [LibrarySearchHit] = []
        var counter = 0
        while sqlite3_step(stmt) == SQLITE_ROW {
            let paperIDStr = columnString(stmt, index: 0) ?? ""
            guard let paperID = UUID(uuidString: paperIDStr) else { continue }
            let blockID = columnString(stmt, index: 1).flatMap { $0.isEmpty ? nil : $0 }
            let annotationID = columnString(stmt, index: 2).flatMap { UUID(uuidString: $0) }
            let sourceStr = columnString(stmt, index: 3) ?? "content"
            let title = columnString(stmt, index: 4) ?? ""
            let authorsStr = columnString(stmt, index: 5) ?? ""
            let rawSnippet = columnString(stmt, index: 6) ?? ""
            let rank = sqlite3_column_double(stmt, 7)

            let (cleanSnippet, matchRange) = Self.extractSnippetMarkers(rawSnippet)
            let source = LibraryHitSource(rawValue: sourceStr) ?? .content
            let authors = authorsStr.isEmpty ? [] : authorsStr.components(separatedBy: ", ")

            counter += 1
            hits.append(LibrarySearchHit(
                id: "\(paperIDStr)-\(counter)",
                paperID: paperID,
                paperTitle: title,
                authors: authors,
                blockID: blockID,
                annotationID: annotationID,
                source: source,
                snippet: cleanSnippet,
                snippetMatchRange: matchRange,
                rank: rank
            ))
        }

        return hits
    }

    // MARK: - Row Builders

    private func insertPaperRows(db: OpaquePointer, paper: Paper, authorsJoined: String) throws {
        let paperIDStr = paper.id.uuidString
        let ordered = paper.inReadingOrder()
        let expander = AbbreviationExpander.collect(from: ordered)

        // Metadata row (title, authors, arxivID)
        let metaBody = [paper.arxivID, paper.title, authorsJoined].compactMap { $0 }.joined(separator: " ")
        try insertFTSRow(
            db: db,
            paperID: paperIDStr,
            blockID: ordered.blocks.first?.id ?? "",
            annotationID: "",
            sourceKind: LibraryHitSource.metadata.rawValue,
            title: paper.title,
            authors: authorsJoined,
            body: metaBody,
            notes: ""
        )

        // Group blocks into compact ~1200-char passages in reading order so even 400 books index rapidly
        // while keeping exact blockID pointing to the primary block of each passage.
        var currentBlockID = ""
        var buffer = ""

        func flushPassage() throws {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                buffer.removeAll(keepingCapacity: true)
                return
            }
            try insertFTSRow(
                db: db,
                paperID: paperIDStr,
                blockID: currentBlockID,
                annotationID: "",
                sourceKind: LibraryHitSource.content.rawValue,
                title: "",
                authors: "",
                body: trimmed,
                notes: ""
            )
            buffer.removeAll(keepingCapacity: true)
            currentBlockID = ""
        }

        for block in ordered.blocks {
            let piece = Self.searchableText(for: block, expander: expander)
            guard !piece.isEmpty else { continue }

            if currentBlockID.isEmpty {
                currentBlockID = block.id
            }
            if !buffer.isEmpty && buffer.count + piece.count > 1200 {
                try flushPassage()
                currentBlockID = block.id
            }
            if !buffer.isEmpty {
                buffer += "\n"
            }
            buffer += piece
        }
        try flushPassage()

        if !ordered.footnotes.isEmpty {
            let fnText = ordered.footnotes.map { "\($0.mark) \($0.content.displayText)" }.joined(separator: "\n")
            if !fnText.isEmpty {
                try insertFTSRow(
                    db: db,
                    paperID: paperIDStr,
                    blockID: ordered.blocks.first?.id ?? "",
                    annotationID: "",
                    sourceKind: LibraryHitSource.content.rawValue,
                    title: "",
                    authors: "",
                    body: fnText,
                    notes: ""
                )
            }
        }
    }

    private func insertNoteRows(
        db: OpaquePointer,
        paperID: String,
        paperTitle: String,
        authorsJoined: String,
        annotations: [Annotation]
    ) throws {
        for annotation in annotations {
            let noteText = annotation.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let tagsText = annotation.tags.joined(separator: " ")
            let quoteText = annotation.anchor.textQuote.exact.trimmingCharacters(in: .whitespacesAndNewlines)
            let combinedNotes = [noteText, tagsText, quoteText].filter { !$0.isEmpty }.joined(separator: "\n")
            guard !combinedNotes.isEmpty else { continue }

            try insertFTSRow(
                db: db,
                paperID: paperID,
                blockID: annotation.anchor.start.blockID,
                annotationID: annotation.id.uuidString,
                sourceKind: LibraryHitSource.note.rawValue,
                title: paperTitle,
                authors: authorsJoined,
                body: "",
                notes: combinedNotes
            )
        }
    }

    private static func searchableText(for block: Block, expander: AbbreviationExpander) -> String {
        var parts: [String] = []

        func appendInlinesWithMathAndAbbrev(_ inlines: [Inline]) {
            let display = inlines.displayText
            if !display.isEmpty {
                parts.append(display)
                let expanded = expander.apply(display)
                if expanded != display {
                    parts.append(expanded)
                }
            }
            for inline in inlines {
                if case .math(let latex, _) = inline,
                   let latex = latex?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !latex.isEmpty {
                    parts.append(latex)
                    let spoken = LatexSpeech.verbalize(latex)
                    if !spoken.isEmpty {
                        parts.append(spoken)
                    }
                }
            }
        }

        switch block.kind {
        case .heading(_, let number, let text):
            let full = [number, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            if !full.isEmpty {
                parts.append(full)
                let expanded = expander.apply(full)
                if expanded != full { parts.append(expanded) }
            }

        case .paragraph(let inlines), .reference(_, let inlines):
            appendInlinesWithMathAndAbbrev(inlines)

        case .list(_, let items):
            for item in items {
                appendInlinesWithMathAndAbbrev(item)
            }

        case .equation(let eq):
            if let num = eq.number, !num.isEmpty { parts.append(num) }
            if let latex = eq.latex, !latex.isEmpty {
                parts.append(latex)
                let spoken = LatexSpeech.verbalize(latex)
                if !spoken.isEmpty { parts.append(spoken) }
            }
            if let raw = eq.rawText, !raw.isEmpty { parts.append(raw) }

        case .table(let table):
            if let label = table.label, !label.isEmpty { parts.append(label) }
            appendInlinesWithMathAndAbbrev(table.caption)
            for row in table.rows {
                for cell in row {
                    appendInlinesWithMathAndAbbrev(cell.content)
                }
            }
            for note in table.notes {
                appendInlinesWithMathAndAbbrev(note)
            }

        case .figure(let fig):
            if let label = fig.label, !label.isEmpty { parts.append(label) }
            appendInlinesWithMathAndAbbrev(fig.caption)

        case .code(let caption, let text):
            if let caption { appendInlinesWithMathAndAbbrev(caption) }
            if !text.isEmpty { parts.append(text) }
        }

        return parts.joined(separator: " ")
    }

    // MARK: - SQLite Helpers

    private struct MetaRow {
        let paperStamp: String
        let notesStamp: String
    }

    private func readMeta(db: OpaquePointer, paperID: String) throws -> MetaRow? {
        let sql = "SELECT paper_stamp, notes_stamp FROM index_meta WHERE paper_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, paperID, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return MetaRow(
            paperStamp: columnString(stmt, index: 0) ?? "",
            notesStamp: columnString(stmt, index: 1) ?? ""
        )
    }

    private func allIndexedPaperIDStrings(db: OpaquePointer) throws -> Set<String> {
        let sql = "SELECT paper_id FROM index_meta;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var ids: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let s = columnString(stmt, index: 0) {
                ids.insert(s)
            }
        }
        return ids
    }

    private func upsertMeta(
        db: OpaquePointer,
        paperID: String,
        paperStamp: String,
        notesStamp: String,
        title: String,
        authors: String
    ) throws {
        let sql = """
            INSERT INTO index_meta (paper_id, paper_stamp, notes_stamp, title, authors)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(paper_id) DO UPDATE SET
                paper_stamp = excluded.paper_stamp,
                notes_stamp = excluded.notes_stamp,
                title = excluded.title,
                authors = excluded.authors;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, paperID, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, paperStamp, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 3, notesStamp, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 4, title, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 5, authors, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func deleteMeta(db: OpaquePointer, paperID: String) throws {
        let sql = "DELETE FROM index_meta WHERE paper_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, paperID, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func deleteAllRows(db: OpaquePointer, paperID: String) throws {
        let sql = "DELETE FROM library_fts WHERE paper_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, paperID, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func deleteNoteRows(db: OpaquePointer, paperID: String) throws {
        let sql = "DELETE FROM library_fts WHERE paper_id = ? AND source_kind = 'note';"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, paperID, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func insertFTSRow(
        db: OpaquePointer,
        paperID: String,
        blockID: String,
        annotationID: String,
        sourceKind: String,
        title: String,
        authors: String,
        body: String,
        notes: String
    ) throws {
        let sql = """
            INSERT INTO library_fts (paper_id, block_id, annotation_id, source_kind, title, authors, body, notes)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, paperID, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, blockID, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 3, annotationID, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 4, sourceKind, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 5, title, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 6, authors, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 7, body, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 8, notes, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw LibrarySearchError.sqlFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func exec(db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw LibrarySearchError.sqlFailed(msg)
        }
    }

    private func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    // MARK: - Query & Stamp Helpers

    static func buildFTSQuery(from rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // If user wrapped query in quotes, preserve phrase query
        if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") && trimmed.count >= 2 {
            let inner = String(trimmed.dropFirst().dropLast())
                .replacingOccurrences(of: "\"", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !inner.isEmpty else { return nil }
            return "\"\(inner)\""
        }

        // Split into alphanumeric terms so FTS5 never chokes on punctuation like `\sum` or `C#`
        let terms = trimmed
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }

        if terms.count == 1 {
            return "\"\(terms[0])\"*"
        }
        return terms.map { "\"\($0)\"" }.joined(separator: " AND ")
    }

    private static func extractSnippetMarkers(_ raw: String) -> (String, Range<Int>?) {
        var clean = ""
        var startOffset: Int?
        var endOffset: Int?
        var cursor = 0

        for ch in raw {
            if ch == "\u{0001}" {
                if startOffset == nil { startOffset = cursor }
            } else if ch == "\u{0002}" {
                endOffset = cursor
            } else {
                clean.append(ch)
                cursor += 1
            }
        }

        if let s = startOffset, let e = endOffset, s < e {
            return (clean, s..<e)
        }
        return (clean, nil)
    }

    private static func computePaperStamp(_ paper: Paper) -> String {
        var hash: UInt64 = 14695981039346656037
        func mix(_ str: String) {
            for byte in str.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1099511628211
            }
            hash ^= 0xFF
            hash &*= 1099511628211
        }
        mix(paper.title)
        mix(paper.authors.joined(separator: "|"))
        mix(String(paper.importedAt.timeIntervalSince1970))
        mix(String(paper.blocks.count))
        mix(String(paper.footnotes.count))
        for block in paper.blocks {
            mix(block.id)
            switch block.kind {
            case .heading(_, let n, let t): mix(n ?? ""); mix(t)
            case .paragraph(let i): mix(i.displayText)
            case .list(_, let items): items.forEach { mix($0.displayText) }
            case .equation(let e): mix(e.latex ?? ""); mix(e.rawText ?? "")
            case .table(let t): mix(t.caption.displayText); mix(String(t.rows.count))
            case .figure(let f): mix(f.caption.displayText)
            case .code(_, let c): mix(c)
            case .reference(_, let r): mix(r.displayText)
            }
        }
        return String(hash, radix: 16)
    }

    private static func computeNotesStamp(_ annotations: [Annotation]) -> String {
        var hash: UInt64 = 14695981039346656037
        func mix(_ str: String) {
            for byte in str.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1099511628211
            }
            hash ^= 0xFF
            hash &*= 1099511628211
        }
        let sorted = annotations.sorted { $0.id.uuidString < $1.id.uuidString }
        mix(String(sorted.count))
        for a in sorted {
            mix(a.id.uuidString)
            mix(String(a.updatedAt.timeIntervalSince1970))
            mix(a.note ?? "")
            mix(a.tags.joined(separator: ","))
        }
        return String(hash, radix: 16)
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
