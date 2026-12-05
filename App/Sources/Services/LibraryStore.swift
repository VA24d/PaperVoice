import ArxivImport
import Foundation
import Observation
import PDFImport
import PaperModel

@Observable
@MainActor
final class LibraryStore {
    private(set) var papers: [Paper] = []
    private(set) var progressByPaperID: [UUID: PlaybackProgress] = [:]
    private(set) var activeImport: ActiveImportStatus?
    var lastError: String?

    let papersRootURL: URL

    init(papersRootURL: URL? = nil) {
        if let papersRootURL {
            self.papersRootURL = papersRootURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.papersRootURL = docs.appendingPathComponent("Papers", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.papersRootURL, withIntermediateDirectories: true)
        loadLibrary()
    }

    func paperDirectory(for paperID: UUID) -> URL {
        papersRootURL.appendingPathComponent(paperID.uuidString, isDirectory: true)
    }

    func originalPDFURL(for paperID: UUID) -> URL {
        paperDirectory(for: paperID).appendingPathComponent("original.pdf")
    }

    func mathCacheURL(for paperID: UUID) -> URL {
        paperDirectory(for: paperID).appendingPathComponent("math_cache.json")
    }

    func loadLibrary() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: papersRootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            papers = []
            progressByPaperID = [:]
            return
        }

        let decoder = Self.makeDecoder()
        var loadedPapers: [Paper] = []
        var loadedProgress: [UUID: PlaybackProgress] = [:]

        for dir in entries {
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }

            let paperURL = dir.appendingPathComponent("paper.json")
            guard let data = try? Data(contentsOf: paperURL),
                  let paper = try? decoder.decode(Paper.self, from: data) else {
                continue
            }
            loadedPapers.append(paper)

            let progressURL = dir.appendingPathComponent("progress.json")
            if let pData = try? Data(contentsOf: progressURL),
               let progress = try? decoder.decode(PlaybackProgress.self, from: pData) {
                loadedProgress[paper.id] = progress
            }
        }

        loadedPapers.sort { $0.importedAt > $1.importedAt }
        papers = loadedPapers
        progressByPaperID = loadedProgress
    }

    @discardableResult
    func importPDF(from sourceURL: URL) async -> Paper? {
        guard activeImport == nil else {
            lastError = "An import is already in progress."
            return nil
        }

        let fileName = sourceURL.lastPathComponent
        activeImport = ActiveImportStatus(fileName: fileName, phase: .copyingPDF)

        let paperID = UUID()
        let paperDir = paperDirectory(for: paperID)
        let imgDir = paperDir.appendingPathComponent("img", isDirectory: true)
        let destinationPDF = paperDir.appendingPathComponent("original.pdf")

        do {
            try Self.copySecurityScopedPDF(from: sourceURL, to: destinationPDF, imgDir: imgDir)

            activeImport?.phase = .tryingArxiv
            var importedPaper: Paper
            do {
                importedPaper = try await Self.importWithArxiv(pdfURL: destinationPDF, assetsDir: paperDir)
            } catch {
                activeImport?.phase = .fallingBackToPDF
                importedPaper = try await Self.importWithPDF(pdfURL: destinationPDF, assetsDir: paperDir)
            }

            activeImport?.phase = .saving
            importedPaper.id = paperID
            try Self.writePaper(importedPaper, to: paperDir)

            papers.insert(importedPaper, at: 0)
            activeImport = nil
            return importedPaper
        } catch {
            try? FileManager.default.removeItem(at: paperDir)
            activeImport = nil
            lastError = "Failed to import \(fileName): \(error.localizedDescription)"
            return nil
        }
    }

    func reimport(paper: Paper, using source: ImportSource) async {
        guard activeImport == nil else {
            lastError = "An import is already in progress."
            return
        }

        let paperDir = paperDirectory(for: paper.id)
        let pdfURL = originalPDFURL(for: paper.id)
        guard FileManager.default.fileExists(atPath: pdfURL.path) else {
            lastError = "Original PDF is missing for \(paper.title)."
            return
        }

        let phase: ImportPhase = (source == .arxivHTML) ? .tryingArxiv : .fallingBackToPDF
        activeImport = ActiveImportStatus(fileName: paper.title, phase: phase)

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("papervoice-reimport-\(UUID().uuidString)", isDirectory: true)
        let stagingImgDir = stagingDir.appendingPathComponent("img", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: stagingImgDir, withIntermediateDirectories: true)

            var updatedPaper: Paper
            switch source {
            case .arxivHTML:
                updatedPaper = try await Self.importWithArxiv(pdfURL: pdfURL, assetsDir: stagingDir)
            case .pdfOnDevice:
                updatedPaper = try await Self.importWithPDF(pdfURL: pdfURL, assetsDir: stagingDir)
            }

            activeImport?.phase = .saving
            updatedPaper.id = paper.id
            updatedPaper.importedAt = paper.importedAt

            try Self.replaceAssetsAndWritePaper(updatedPaper, from: stagingDir, to: paperDir)
            try? FileManager.default.removeItem(at: stagingDir)

            if let idx = papers.firstIndex(where: { $0.id == paper.id }) {
                papers[idx] = updatedPaper
            }
            progressByPaperID.removeValue(forKey: paper.id)
            activeImport = nil
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            activeImport = nil
            lastError = "Re-import failed: \(error.localizedDescription)"
        }
    }

    func delete(paper: Paper) {
        let dir = paperDirectory(for: paper.id)
        try? FileManager.default.removeItem(at: dir)
        papers.removeAll { $0.id == paper.id }
        progressByPaperID.removeValue(forKey: paper.id)
    }

    func progress(for paperID: UUID) -> PlaybackProgress? {
        progressByPaperID[paperID]
    }

    func saveProgress(utteranceID: Int, for paperID: UUID) {
        let progress = PlaybackProgress(utteranceID: utteranceID, updatedAt: .now)
        progressByPaperID[paperID] = progress
        let progressURL = paperDirectory(for: paperID).appendingPathComponent("progress.json")
        do {
            let data = try Self.makeEncoder().encode(progress)
            try data.write(to: progressURL, options: .atomic)
        } catch {
            // Non-fatal: in-memory progress remains updated.
        }
    }

    // MARK: - Nonisolated File & Import Helpers

    private nonisolated static func copySecurityScopedPDF(from sourceURL: URL, to destinationURL: URL, imgDir: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let fm = FileManager.default
        try fm.createDirectory(at: imgDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.copyItem(at: sourceURL, to: destinationURL)
    }

    private nonisolated static func importWithArxiv(pdfURL: URL, assetsDir: URL) async throws -> Paper {
        let importer = ArxivImporter()
        return try await importer.importPaper(pdfURL: pdfURL, assetsDir: assetsDir)
    }

    private nonisolated static func importWithPDF(pdfURL: URL, assetsDir: URL) async throws -> Paper {
        let importer = PDFImporter()
        return try await importer.importPaper(pdfURL: pdfURL, assetsDir: assetsDir)
    }

    private nonisolated static func writePaper(_ paper: Paper, to paperDir: URL) throws {
        let data = try makeEncoder().encode(paper)
        let paperURL = paperDir.appendingPathComponent("paper.json")
        try data.write(to: paperURL, options: .atomic)
    }

    private nonisolated static func replaceAssetsAndWritePaper(_ paper: Paper, from stagingDir: URL, to paperDir: URL) throws {
        let fm = FileManager.default
        let destImg = paperDir.appendingPathComponent("img", isDirectory: true)
        let srcImg = stagingDir.appendingPathComponent("img", isDirectory: true)

        if fm.fileExists(atPath: destImg.path) {
            try fm.removeItem(at: destImg)
        }
        if fm.fileExists(atPath: srcImg.path) {
            try fm.moveItem(at: srcImg, to: destImg)
        } else {
            try fm.createDirectory(at: destImg, withIntermediateDirectories: true)
        }

        try? fm.removeItem(at: paperDir.appendingPathComponent("progress.json"))
        try? fm.removeItem(at: paperDir.appendingPathComponent("math_cache.json"))
        try writePaper(paper, to: paperDir)
    }

    private nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
