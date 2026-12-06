import Foundation
import PaperModel
import SwiftUI
import UniformTypeIdentifiers

enum PaperDragConstants {
    static let openPaperActivityType = "local.papervoice.openPaper"
    static let paperIDUserInfoKey = "paperID"

    @MainActor
    static func makeItemProvider(for paper: Paper) -> NSItemProvider {
        let provider = NSItemProvider()
        let activity = NSUserActivity(activityType: openPaperActivityType)
        activity.title = paper.title
        activity.targetContentIdentifier = "\(openPaperActivityType)/\(paper.id.uuidString)"
        activity.userInfo = [paperIDUserInfoKey: paper.id.uuidString]
        provider.registerObject(activity, visibility: .all)
        provider.registerObject(paper.id.uuidString as NSString, visibility: .all)
        return provider
    }

    static func extractPaperID(from userActivity: NSUserActivity) -> UUID? {
        if let raw = userActivity.userInfo?[paperIDUserInfoKey] as? String,
           let id = UUID(uuidString: raw) {
            return id
        }
        if let target = userActivity.targetContentIdentifier,
           let last = target.split(separator: "/").last,
           let id = UUID(uuidString: String(last)) {
            return id
        }
        return nil
    }
}

enum PaperDropHandler {
    static let acceptedFileTypes: [UTType] = [.pdf, .epubBook, .papervoicePaper, .fileURL]
    static let acceptedCollectionDropTypes: [UTType] = [.plainText, .pdf, .epubBook, .papervoicePaper, .fileURL]

    private static let importableFileTypes: [UTType] = [.papervoicePaper, .epubBook, .pdf]
    private static let supportedExtensions: Set<String> = ["pdf", "epub", "papervoice"]

    @MainActor
    static func handleFileDrop(providers: [NSItemProvider], libraryStore: LibraryStore) -> Bool {
        var acceptedAny = false

        for provider in providers {
            if let matchedType = importableFileTypes.first(where: {
                provider.hasItemConformingToTypeIdentifier($0.identifier)
            }) {
                acceptedAny = true
                provider.loadFileRepresentation(forTypeIdentifier: matchedType.identifier) { tempURL, _ in
                    guard let tempURL,
                          let stagedURL = stageDroppedFileSynchronously(from: tempURL, fallbackExtension: matchedType.preferredFilenameExtension) else {
                        return
                    }
                    Task { @MainActor in
                        libraryStore.enqueueImports(urls: [stagedURL])
                    }
                }
            } else if provider.canLoadObject(ofClass: URL.self) {
                acceptedAny = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url,
                          supportedExtensions.contains(url.pathExtension.lowercased()) else {
                        return
                    }
                    Task { @MainActor in
                        libraryStore.enqueueImports(urls: [url])
                    }
                }
            }
        }

        return acceptedAny
    }

    @MainActor
    static func handleCollectionDrop(
        providers: [NSItemProvider],
        into collectionID: UUID,
        libraryStore: LibraryStore
    ) -> Bool {
        var handled = false

        for provider in providers {
            if provider.canLoadObject(ofClass: NSString.self) {
                handled = true
                _ = provider.loadObject(ofClass: NSString.self) { item, _ in
                    guard let raw = item as? String,
                          let paperID = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                        return
                    }
                    Task { @MainActor in
                        guard libraryStore.papers.contains(where: { $0.id == paperID }),
                              let collection = libraryStore.collections.first(where: { $0.id == collectionID }),
                              !collection.paperIDs.contains(paperID) else {
                            return
                        }
                        libraryStore.togglePaper(paperID, inCollection: collectionID)
                    }
                }
            }
        }

        if handleFileDrop(providers: providers, libraryStore: libraryStore) {
            handled = true
        }

        return handled
    }

    private nonisolated static func stageDroppedFileSynchronously(from sourceURL: URL, fallbackExtension: String?) -> URL? {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("papervoice-drop-stage", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            var fileName = sourceURL.lastPathComponent
            if fileName.isEmpty {
                let ext = fallbackExtension ?? "pdf"
                fileName = "Document.\(ext)"
            }
            let destURL = stagingDir.appendingPathComponent(fileName)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: sourceURL, to: destURL)
            return destURL
        } catch {
            return nil
        }
    }
}
