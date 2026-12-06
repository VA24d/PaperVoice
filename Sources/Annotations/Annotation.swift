import Foundation

/// System palette colors for highlights and underlines.
public enum AnnotationColor: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case yellow
    case green
    case blue
    case pink
    case purple

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .pink: "Pink"
        case .purple: "Purple"
        }
    }
}

/// Visual style for a text/block annotation.
public enum AnnotationKind: Codable, Sendable, Hashable {
    case highlight(AnnotationColor)
    case underline(AnnotationColor)

    public static var underline: AnnotationKind { .underline(.blue) }

    public var color: AnnotationColor {
        switch self {
        case .highlight(let c), .underline(let c):
            return c
        }
    }

    public var isUnderline: Bool {
        if case .underline = self { return true }
        return false
    }

    public var displayName: String {
        switch self {
        case .highlight(let color): "\(color.displayName) Highlight"
        case .underline(let color): "\(color.displayName) Underline"
        }
    }
}

/// Open/resolved state for an annotation the author flagged as something to fix in the draft.
public enum IssueStatus: String, Codable, Sendable, Hashable, CaseIterable {
    case open
    case resolved
}

/// Marks an annotation as an issue to fix. Stored beside the normal `kind` so older app versions,
/// which ignore this field, still show the annotation as a plain underline.
public struct IssueInfo: Codable, Sendable, Hashable {
    public var status: IssueStatus
    public var resolvedAt: Date?

    public init(status: IssueStatus = .open, resolvedAt: Date? = nil) {
        self.status = status
        self.resolvedAt = resolvedAt
    }

    public var isOpen: Bool { status == .open }
}

extension AnnotationKind {
    /// Kind that issues are stored with (a pink underline), so older app versions show a sensible mark.
    /// The reader draws issues in red from `Annotation.issue`, not from this kind.
    public static var issue: AnnotationKind { .underline(.pink) }
}

/// A highlight, underline, text note, or PencilKit sketch attached to a `Paper` location.
public struct Annotation: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var paperID: UUID
    public var anchor: AnnotationAnchor
    public var kind: AnnotationKind
    public var note: String?
    /// Serialized `PKDrawing.dataRepresentation()` bytes.
    public var drawingData: Data?
    public var tags: [String]
    /// Non-nil when the author flagged this as an issue to fix in the draft.
    public var issue: IssueInfo?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        paperID: UUID,
        anchor: AnnotationAnchor,
        kind: AnnotationKind = .highlight(.yellow),
        note: String? = nil,
        drawingData: Data? = nil,
        tags: [String] = [],
        issue: IssueInfo? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.paperID = paperID
        self.anchor = anchor
        self.kind = kind
        self.note = note
        self.drawingData = drawingData
        self.tags = tags
        self.issue = issue
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var isIssue: Bool { issue != nil }
    public var isOpenIssue: Bool { issue?.isOpen == true }
    public var isResolvedIssue: Bool { issue?.status == .resolved }

    public var hasNoteContent: Bool {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !trimmed.isEmpty || (drawingData?.isEmpty == false)
    }
}

/// Deletion tombstone for Files-folder sync so deleted annotations stay deleted across devices.
public struct AnnotationTombstone: Codable, Sendable, Hashable {
    public var id: UUID
    public var at: Date

    public init(id: UUID, at: Date = .now) {
        self.id = id
        self.at = at
    }
}

/// Persisted per-paper annotation bundle stored at `Documents/Papers/<uuid>/annotations.json`.
public struct PaperAnnotationsDocument: Codable, Sendable, Equatable {
    public var paperID: UUID
    public var annotations: [Annotation]
    public var deleted: [AnnotationTombstone]

    public init(
        paperID: UUID,
        annotations: [Annotation] = [],
        deleted: [AnnotationTombstone] = []
    ) {
        self.paperID = paperID
        self.annotations = annotations
        self.deleted = deleted
    }

    public mutating func upsert(_ annotation: Annotation) {
        deleted.removeAll { $0.id == annotation.id }
        if let idx = annotations.firstIndex(where: { $0.id == annotation.id }) {
            annotations[idx] = annotation
        } else {
            annotations.append(annotation)
        }
    }

    public mutating func delete(id: UUID, at date: Date = .now) {
        annotations.removeAll { $0.id == id }
        if let idx = deleted.firstIndex(where: { $0.id == id }) {
            deleted[idx].at = max(deleted[idx].at, date)
        } else {
            deleted.append(AnnotationTombstone(id: id, at: date))
        }
    }

    /// Last-writer-wins merge per annotation ID with deletion tombstones, mirroring `SyncService`.
    public static func merge(_ local: PaperAnnotationsDocument, _ remote: PaperAnnotationsDocument) -> PaperAnnotationsDocument {
        var tombstoneByID: [UUID: Date] = [:]
        for t in local.deleted + remote.deleted {
            if let existing = tombstoneByID[t.id] {
                tombstoneByID[t.id] = max(existing, t.at)
            } else {
                tombstoneByID[t.id] = t.at
            }
        }

        var winningByID: [UUID: Annotation] = [:]
        for item in local.annotations {
            if let existing = winningByID[item.id] {
                if item.updatedAt > existing.updatedAt {
                    winningByID[item.id] = item
                }
            } else {
                winningByID[item.id] = item
            }
        }
        for item in remote.annotations {
            if let existing = winningByID[item.id] {
                if item.updatedAt > existing.updatedAt {
                    winningByID[item.id] = item
                } else if item.updatedAt == existing.updatedAt {
                    // Deterministic tie-breaker: prefer richer note/drawing content.
                    let existingScore = (existing.note?.count ?? 0) + (existing.drawingData?.count ?? 0)
                    let incomingScore = (item.note?.count ?? 0) + (item.drawingData?.count ?? 0)
                    if incomingScore > existingScore {
                        winningByID[item.id] = item
                    }
                }
            } else {
                winningByID[item.id] = item
            }
        }

        // Apply tombstones: deletion wins unless the annotation was updated strictly after the tombstone.
        for (id, deletedAt) in tombstoneByID {
            if let item = winningByID[id] {
                if item.updatedAt > deletedAt {
                    tombstoneByID.removeValue(forKey: id)
                } else {
                    winningByID.removeValue(forKey: id)
                }
            }
        }

        let mergedAnnotations = winningByID.values.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt < $1.createdAt
            }
            return $0.id.uuidString < $1.id.uuidString
        }
        let mergedTombstones = tombstoneByID
            .map { AnnotationTombstone(id: $0.key, at: $0.value) }
            .sorted { $0.at > $1.at }

        return PaperAnnotationsDocument(
            paperID: local.paperID,
            annotations: mergedAnnotations,
            deleted: mergedTombstones
        )
    }

    public func merged(with other: PaperAnnotationsDocument) -> PaperAnnotationsDocument {
        Self.merge(self, other)
    }
}

/// Atomic JSON persistence for `Documents/Papers/<uuid>/annotations.json`.
public enum AnnotationStorage {
    public static let fileName = "annotations.json"

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func fileURL(in paperDirectory: URL) -> URL {
        paperDirectory.appendingPathComponent(fileName)
    }

    public static func load(from paperDirectory: URL) -> PaperAnnotationsDocument? {
        let url = fileURL(in: paperDirectory)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? makeDecoder().decode(PaperAnnotationsDocument.self, from: data)
    }

    public static func loadOrCreate(paperID: UUID, in paperDirectory: URL) -> PaperAnnotationsDocument {
        load(from: paperDirectory) ?? PaperAnnotationsDocument(paperID: paperID)
    }

    public static func save(_ document: PaperAnnotationsDocument, to paperDirectory: URL) throws {
        try FileManager.default.createDirectory(at: paperDirectory, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(document)
        let url = fileURL(in: paperDirectory)
        try data.write(to: url, options: .atomic)
    }

    /// Encodes a `PaperAnnotationsDocument` to JSON bytes (for NSFileCoordinator sync writes).
    public static func encode(_ document: PaperAnnotationsDocument) throws -> Data {
        try makeEncoder().encode(document)
    }

    /// Decodes a `PaperAnnotationsDocument` from JSON bytes.
    public static func decode(_ data: Data) throws -> PaperAnnotationsDocument {
        try makeDecoder().decode(PaperAnnotationsDocument.self, from: data)
    }
}
