import Foundation
import LinkImport
import Observation

/// Resolves a pasted link or ID, downloads the paper to a temp file and hands it to the library import queue.
@MainActor
@Observable
final class LinkImportService {
    /// One instance for the app, so a `papervoice://add?url=` deep link can reach the library's sheet.
    static let shared = LinkImportService()

    /// Text from a deep link, waiting for the library to show the Add from Link sheet.
    var pendingLinkText: String?

    enum Status: Equatable {
        case idle
        case resolving
        case downloading(host: String)
        case importing(name: String)
        case done(name: String)
        case failed(LinkImportError)
    }

    private(set) var status: Status = .idle
    private var task: Task<Void, Never>?

    /// Optional contact for OpenAlex's polite pool. Left nil: the app sends no identifier.
    var openAlexMailto: String?

    var isBusy: Bool {
        switch status {
        case .resolving, .downloading, .importing: true
        default: false
        }
    }

    static func classify(_ text: String) -> LinkTarget? { LinkClassifier.classify(text) }

    /// Starts the import; progress is published through `status`.
    func add(_ text: String, to libraryStore: LibraryStore) {
        guard !isBusy else { return }
        status = .resolving
        let importer = LinkImporter(mailto: openAlexMailto)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("papervoice-link-downloads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        task = Task { [weak self] in
            let weakSelf = self
            do {
                let file = try await importer.fetch(text, into: dir) { stage in
                    Task { @MainActor in
                        switch stage {
                        case .resolving: weakSelf?.status = .resolving
                        case .downloading(let host): weakSelf?.status = .downloading(host: host)
                        }
                    }
                }
                guard let self else { return }
                let name = file.deletingPathExtension().lastPathComponent
                self.status = .importing(name: name)
                libraryStore.enqueueImports(urls: [file])
                self.status = .done(name: name)
            } catch let error as LinkImportError {
                self?.status = .failed(error)
            } catch is CancellationError {
                self?.status = .idle
            } catch {
                self?.status = .failed(.network(error.localizedDescription))
            }
        }
    }

    func cancel() {
        task?.cancel()
        status = .idle
    }

    func reset() { if !isBusy { status = .idle } }

    /// Handles `papervoice://add?url=...` and plain http(s) links shared to the app. Returns the text to import, if any.
    static func linkText(from url: URL) -> String? {
        if url.scheme?.lowercased() == "papervoice" {
            guard url.host?.lowercased() == "add",
                  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let value = items.first(where: { $0.name == "url" || $0.name == "id" })?.value,
                  LinkClassifier.classify(value) != nil else { return nil }
            return value
        }
        if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.pathExtension.lowercased() != "pdf",
           LinkClassifier.classify(url.absoluteString) != nil { return url.absoluteString }
        return nil
    }
}
