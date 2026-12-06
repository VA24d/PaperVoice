import Annotations
import Foundation
import Observation
import PaperModel

@Observable
@MainActor
final class AnnotationStore {
    static let shared = AnnotationStore()

    private(set) var documentsByPaperID: [UUID: PaperAnnotationsDocument] = [:]
    private(set) var isSearchingLibrary: Bool = false
    private(set) var librarySearchHits: [LibrarySearchHit] = []
    private(set) var lastError: String?

    var activeColor: AnnotationColor = .yellow
    var activeStyleIsUnderline: Bool = false
    var isPencilHighlighterActive: Bool = false
    var isPencilEraserActive: Bool = false

    var doubleTapSentenceToHighlight: Bool {
        didSet {
            UserDefaults.standard.set(doubleTapSentenceToHighlight, forKey: Keys.doubleTapHighlight)
        }
    }

    private enum Keys {
        static let doubleTapHighlight = "papervoice.doubleTapSentenceToHighlight"
    }

    private let papersRootURL: URL
    private var searchIndex: LibrarySearchIndex?

    init(papersRootURL: URL? = nil) {
        if let papersRootURL {
            self.papersRootURL = papersRootURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.papersRootURL = docs.appendingPathComponent("Papers", isDirectory: true)
        }
        self.doubleTapSentenceToHighlight = UserDefaults.standard.bool(forKey: Keys.doubleTapHighlight)
    }

    var currentKind: AnnotationKind {
        activeStyleIsUnderline ? .underline(activeColor) : .highlight(activeColor)
    }

    func paperDirectory(for paperID: UUID) -> URL {
        papersRootURL.appendingPathComponent(paperID.uuidString, isDirectory: true)
    }

    func annotatedPDFURL(for paperID: UUID) -> URL {
        paperDirectory(for: paperID).appendingPathComponent("annotated.pdf")
    }

    func pdfInkSidecarURL(for paperID: UUID) -> URL {
        paperDirectory(for: paperID).appendingPathComponent("pdf_ink.json")
    }

    func togglePencilHighlighterOrEraser() {
        if isPencilEraserActive {
            isPencilEraserActive = false
            isPencilHighlighterActive = true
        } else if isPencilHighlighterActive {
            isPencilHighlighterActive = false
            isPencilEraserActive = true
        } else {
            isPencilHighlighterActive = true
            isPencilEraserActive = false
        }
    }

    // MARK: - Loading & Persistence

    func annotations(for paperID: UUID) -> [Annotation] {
        if let cached = documentsByPaperID[paperID] {
            return cached.annotations
        }
        // Never write observed state from here: views call this while evaluating `body`.
        return AnnotationStorage.loadOrCreate(paperID: paperID, in: paperDirectory(for: paperID)).annotations
    }

    func resolvedSegmentsByBlockID(for paper: Paper) -> [String: [(annotation: Annotation, segment: ResolvedAnchorSegment)]] {
        let items = annotations(for: paper.id)
        var map: [String: [(annotation: Annotation, segment: ResolvedAnchorSegment)]] = [:]
        for item in items {
            for seg in item.anchor.resolvedSegments(in: paper) {
                map[seg.blockID, default: []].append((item, seg))
            }
        }
        return map
    }

    @discardableResult
    func loadAnnotations(for paper: Paper) -> [Annotation] {
        let dir = paperDirectory(for: paper.id)
        var doc = AnnotationStorage.loadOrCreate(paperID: paper.id, in: dir)

        // Re-attach anchors in case the paper was re-imported since annotations were created.
        var didReattach = false
        for idx in doc.annotations.indices {
            let current = doc.annotations[idx].anchor
            let res = current.reattach(to: paper)
            if res.isAttached && res.anchor != current {
                doc.annotations[idx].anchor = res.anchor
                didReattach = true
            }
        }
        if didReattach {
            try? AnnotationStorage.save(doc, to: dir)
        }
        documentsByPaperID[paper.id] = doc
        return doc.annotations
    }

    func loadAllAnnotations(for papers: [Paper]) {
        for paper in papers {
            if documentsByPaperID[paper.id] == nil {
                documentsByPaperID[paper.id] = AnnotationStorage.loadOrCreate(
                    paperID: paper.id,
                    in: paperDirectory(for: paper.id)
                )
            }
        }
    }

    func allAnnotations(for papers: [Paper]) -> [Annotation] {
        loadAllAnnotations(for: papers)
        return papers.flatMap { documentsByPaperID[$0.id]?.annotations ?? [] }
    }

    // MARK: - Mutations

    @discardableResult
    func addAnnotation(
        for paper: Paper,
        anchor: AnnotationAnchor,
        kind: AnnotationKind? = nil,
        note: String? = nil,
        drawingData: Data? = nil,
        tags: [String] = [],
        issue: IssueInfo? = nil
    ) -> Annotation {
        let resolvedKind = kind ?? currentKind
        let now = Date.now
        let annotation = Annotation(
            paperID: paper.id,
            anchor: anchor,
            kind: resolvedKind,
            note: note,
            drawingData: drawingData,
            tags: tags,
            issue: issue,
            createdAt: now,
            updatedAt: now
        )
        upsert(annotation, paper: paper)
        return annotation
    }

    @discardableResult
    func highlightUtterance(
        _ utterance: Utterance,
        in paper: Paper,
        kind: AnnotationKind? = nil
    ) -> Annotation? {
        guard let anchor = SentenceRangeResolver.anchor(for: utterance, in: paper) else {
            return nil
        }
        return addAnnotation(for: paper, anchor: anchor, kind: kind)
    }

    func upsert(_ annotation: Annotation, paper: Paper) {
        var doc = documentsByPaperID[paper.id]
            ?? AnnotationStorage.loadOrCreate(paperID: paper.id, in: paperDirectory(for: paper.id))
        var updated = annotation
        updated.updatedAt = .now
        doc.upsert(updated)
        documentsByPaperID[paper.id] = doc
        save(doc, paper: paper)
    }

    func deleteAnnotation(id: UUID, paper: Paper) {
        var doc = documentsByPaperID[paper.id]
            ?? AnnotationStorage.loadOrCreate(paperID: paper.id, in: paperDirectory(for: paper.id))
        doc.delete(id: id, at: .now)
        documentsByPaperID[paper.id] = doc
        save(doc, paper: paper)
    }

    func updateKind(id: UUID, kind: AnnotationKind, paper: Paper) {
        var doc = documentsByPaperID[paper.id]
            ?? AnnotationStorage.loadOrCreate(paperID: paper.id, in: paperDirectory(for: paper.id))
        guard let idx = doc.annotations.firstIndex(where: { $0.id == id }) else { return }
        doc.annotations[idx].kind = kind
        doc.annotations[idx].updatedAt = .now
        documentsByPaperID[paper.id] = doc
        save(doc, paper: paper)
    }

    // MARK: - Issues

    /// Creates an open issue on `anchor`, or flags the annotation already on exactly that anchor.
    @discardableResult
    func addIssue(for paper: Paper, anchor: AnnotationAnchor) -> Annotation {
        if let existing = annotations(for: paper.id).first(where: {
            $0.anchor.start == anchor.start && $0.anchor.end == anchor.end
        }) {
            return markAsIssue(existing, paper: paper)
        }
        return addAnnotation(for: paper, anchor: anchor, kind: .issue, issue: IssueInfo())
    }

    /// Flags an existing annotation as an open issue (keeps its note, colour and tags).
    @discardableResult
    func markAsIssue(_ annotation: Annotation, paper: Paper) -> Annotation {
        var updated = annotation
        if updated.issue == nil { updated.issue = IssueInfo() }
        upsert(updated, paper: paper)
        return updated
    }

    /// Turns an issue back into a plain annotation.
    func clearIssue(id: UUID, paper: Paper) {
        mutate(id: id, paper: paper) { $0.issue = nil }
    }

    func setIssueStatus(id: UUID, status: IssueStatus, paper: Paper) {
        mutate(id: id, paper: paper) { item in
            guard item.issue != nil else { return }
            item.issue = IssueInfo(status: status, resolvedAt: status == .resolved ? .now : nil)
        }
    }

    /// Open issues in a paper, in reading order, for "Next Issue".
    func openIssues(for paper: Paper) -> [Annotation] {
        let ordered = paper.inReadingOrder()
        let index = Dictionary(uniqueKeysWithValues: ordered.blocks.enumerated().map { ($1.id, $0) })
        return annotations(for: paper.id)
            .filter(\.isOpenIssue)
            .sorted { l, r in
                let li = index[l.anchor.start.blockID] ?? Int.max
                let ri = index[r.anchor.start.blockID] ?? Int.max
                if li != ri { return li < ri }
                if l.anchor.start.position.inline != r.anchor.start.position.inline {
                    return l.anchor.start.position.inline < r.anchor.start.position.inline
                }
                return l.anchor.start.position.offset < r.anchor.start.position.offset
            }
    }

    private func mutate(id: UUID, paper: Paper, _ change: (inout Annotation) -> Void) {
        var doc = documentsByPaperID[paper.id]
            ?? AnnotationStorage.loadOrCreate(paperID: paper.id, in: paperDirectory(for: paper.id))
        guard let idx = doc.annotations.firstIndex(where: { $0.id == id }) else { return }
        change(&doc.annotations[idx])
        doc.annotations[idx].updatedAt = .now
        documentsByPaperID[paper.id] = doc
        save(doc, paper: paper)
    }

    func reloadFromDisk(paperID: UUID) {
        let dir = paperDirectory(for: paperID)
        documentsByPaperID[paperID] = AnnotationStorage.loadOrCreate(paperID: paperID, in: dir)
    }

    private func save(_ doc: PaperAnnotationsDocument, paper: Paper) {
        do {
            try AnnotationStorage.save(doc, to: paperDirectory(for: paper.id))
            lastError = nil
            Task { [weak self] in
                await self?.refreshSearchIndexForPaper(paper, annotations: doc.annotations)
            }
        } catch {
            lastError = "Failed to save annotations: \(error.localizedDescription)"
        }
    }

    // MARK: - Export

    func issuesChecklist(for paper: Paper, includeResolved: Bool = true) -> String {
        MarkdownExporter.issuesChecklist(
            paper: paper,
            annotations: loadAnnotations(for: paper),
            includeResolved: includeResolved
        )
    }

    func markdownExport(for paper: Paper) -> String {
        let items = loadAnnotations(for: paper)
        return MarkdownExporter.export(paper: paper, annotations: items)
    }

    // MARK: - Search

    func inPaperSearch(
        paper: Paper,
        query: String,
        options: PaperSearchOptions = PaperSearchOptions()
    ) -> [PaperSearchResult] {
        PaperSearchIndex(paper: paper).search(query, options: options)
    }

    func syncLibrarySearchIndex(papers: [Paper]) async {
        do {
            let index = try ensureSearchIndex()
            var byPaper: [UUID: [Annotation]] = [:]
            for paper in papers {
                let doc = documentsByPaperID[paper.id]
                    ?? AnnotationStorage.loadOrCreate(paperID: paper.id, in: paperDirectory(for: paper.id))
                documentsByPaperID[paper.id] = doc
                byPaper[paper.id] = doc.annotations
            }
            _ = try await index.syncLibrary(papers: papers, annotationsByPaperID: byPaper)
        } catch {
            lastError = "Search indexing failed: \(error.localizedDescription)"
        }
    }

    func searchLibrary(query: String, papers: [Paper]) async -> [LibrarySearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            librarySearchHits = []
            return []
        }
        isSearchingLibrary = true
        defer { isSearchingLibrary = false }
        do {
            let index = try ensureSearchIndex()
            let indexed = try await index.indexedPaperIDs()
            if indexed.count != papers.count {
                await syncLibrarySearchIndex(papers: papers)
            }
            let hits = try await index.search(query: trimmed, limit: 120)
            librarySearchHits = hits
            return hits
        } catch {
            lastError = "Library search failed: \(error.localizedDescription)"
            return []
        }
    }

    private func refreshSearchIndexForPaper(_ paper: Paper, annotations: [Annotation]) async {
        guard let index = try? ensureSearchIndex() else { return }
        _ = try? await index.indexPaper(paper, annotations: annotations)
    }

    private func ensureSearchIndex() throws -> LibrarySearchIndex {
        if let searchIndex {
            return searchIndex
        }
        let dbURL = papersRootURL.appendingPathComponent("search_index.sqlite")
        let created = try LibrarySearchIndex(databaseURL: dbURL)
        self.searchIndex = created
        return created
    }
}
