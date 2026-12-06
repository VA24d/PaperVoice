import Foundation
import PaperModel
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension UTType {
    static let papervoicePaper = UTType(exportedAs: "local.papervoice.paper")
    static let epubBook = UTType("org.idpf.epub-container") ?? UTType(filenameExtension: "epub") ?? .data
}

struct PaperCollection: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var paperIDs: [UUID]

    init(id: UUID = UUID(), name: String, paperIDs: [UUID] = []) {
        self.id = id
        self.name = name
        self.paperIDs = paperIDs
    }
}

struct PaperTombstone: Codable, Hashable, Sendable {
    var id: UUID
    var at: Date
}

struct LibraryMetadata: Codable, Equatable, Sendable {
    var collections: [PaperCollection]
    var deleted: [PaperTombstone]
    var lastOpened: [String: Date]?
    var utteranceCounts: [String: Int]?

    init(
        collections: [PaperCollection] = [],
        deleted: [PaperTombstone] = [],
        lastOpened: [String: Date]? = nil,
        utteranceCounts: [String: Int]? = nil
    ) {
        self.collections = collections
        self.deleted = deleted
        self.lastOpened = lastOpened
        self.utteranceCounts = utteranceCounts
    }
}

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case recentlyOpened
    case recentlyAdded
    case title

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .recentlyOpened: "Recently Opened"
        case .recentlyAdded: "Recently Added"
        case .title: "Title"
        }
    }
}

enum LibraryLayoutMode: String, CaseIterable, Codable, Identifiable {
    case grid
    case list

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .grid: "Grid"
        case .list: "List"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        }
    }
}

enum ImportItemStatus: Equatable, Sendable {
    case queued
    case inProgress(ImportPhase)
    case succeeded(paperID: UUID, title: String)
    case failed(String)
}

struct ImportQueueItem: Identifiable, Equatable, Sendable {
    let id: UUID
    let fileName: String
    var status: ImportItemStatus

    init(id: UUID = UUID(), fileName: String, status: ImportItemStatus = .queued) {
        self.id = id
        self.fileName = fileName
        self.status = status
    }
}

enum ReaderTheme: String, CaseIterable, Codable, Identifiable {
    case light
    case sepia
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: "Light"
        case .sepia: "Sepia"
        case .dark: "Dark"
        }
    }

    var backgroundColor: Color {
        switch self {
        case .light: Color(.systemBackground)
        case .sepia: Color(red: 0.969, green: 0.941, blue: 0.878)
        case .dark: Color(red: 0.102, green: 0.106, blue: 0.118)
        }
    }

    var secondaryBackgroundColor: Color {
        switch self {
        case .light: Color(.secondarySystemBackground)
        case .sepia: Color(red: 0.925, green: 0.886, blue: 0.804)
        case .dark: Color(red: 0.157, green: 0.165, blue: 0.184)
        }
    }

    var textColor: Color {
        switch self {
        case .light: Color(.label)
        case .sepia: Color(red: 0.235, green: 0.192, blue: 0.145)
        case .dark: Color(red: 0.918, green: 0.925, blue: 0.941)
        }
    }

    var uiTextColor: UIColor {
        switch self {
        case .light: .label
        case .sepia: UIColor(red: 0.235, green: 0.192, blue: 0.145, alpha: 1)
        case .dark: UIColor(red: 0.918, green: 0.925, blue: 0.941, alpha: 1)
        }
    }

    var mutedTextColor: Color {
        switch self {
        case .light: Color(.secondaryLabel)
        case .sepia: Color(red: 0.486, green: 0.424, blue: 0.349)
        case .dark: Color(red: 0.620, green: 0.643, blue: 0.686)
        }
    }

    var highlightBackgroundColor: Color {
        switch self {
        case .light: Color.yellow.opacity(0.32)
        case .sepia: Color.orange.opacity(0.24)
        case .dark: Color.accentColor.opacity(0.30)
        }
    }

    var uiHighlightColor: UIColor {
        switch self {
        case .light: UIColor.systemYellow.withAlphaComponent(0.35)
        case .sepia: UIColor.systemOrange.withAlphaComponent(0.26)
        case .dark: UIColor.systemBlue.withAlphaComponent(0.34)
        }
    }

    var blockHighlightBackgroundColor: Color {
        switch self {
        case .light: Color.accentColor.opacity(0.08)
        case .sepia: Color.orange.opacity(0.10)
        case .dark: Color.accentColor.opacity(0.14)
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light: .light
        case .sepia: .light
        case .dark: .dark
        }
    }
}

struct ReaderPreferences: Codable, Equatable {
    var theme: ReaderTheme = .light
    var fontSize: Double = 19.0
    var lineSpacing: Double = 7.0
    var showSummaries: Bool = true
    var focusMode: Bool = false

    init(
        theme: ReaderTheme = .light,
        fontSize: Double = 19.0,
        lineSpacing: Double = 7.0,
        showSummaries: Bool = true,
        focusMode: Bool = false
    ) {
        self.theme = theme
        self.fontSize = fontSize
        self.lineSpacing = lineSpacing
        self.showSummaries = showSummaries
        self.focusMode = focusMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ReaderPreferences()
        theme = (try? container.decodeIfPresent(ReaderTheme.self, forKey: .theme)) ?? defaults.theme
        fontSize = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? defaults.fontSize
        lineSpacing = try container.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? defaults.lineSpacing
        showSummaries = try container.decodeIfPresent(Bool.self, forKey: .showSummaries) ?? defaults.showSummaries
        focusMode = try container.decodeIfPresent(Bool.self, forKey: .focusMode) ?? defaults.focusMode
    }
}

struct PlaybackProgress: Codable, Equatable, Sendable {
    var utteranceID: Int
    var updatedAt: Date
}

enum VoiceEngineChoice: String, CaseIterable, Codable, Identifiable {
    case kokoro
    case apple

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .kokoro: "Kokoro Neural"
        case .apple: "Apple System"
        }
    }
}

enum ImportPhase: Equatable, Sendable {
    case copyingPDF
    case tryingArxiv
    case fallingBackToPDF
    case saving

    var description: String {
        switch self {
        case .copyingPDF: "Copying PDF..."
        case .tryingArxiv: "Checking arXiv HTML..."
        case .fallingBackToPDF: "Extracting layout from PDF..."
        case .saving: "Saving paper..."
        }
    }
}

struct ActiveImportStatus: Identifiable, Equatable, Sendable {
    let id = UUID()
    let fileName: String
    var phase: ImportPhase
}

struct OutlineEntry: Identifiable, Hashable {
    let id: String
    let level: Int
    let number: String?
    let text: String
    let pageIndex: Int?
}
