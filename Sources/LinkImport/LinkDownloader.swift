import Foundation

/// Downloads a candidate and validates it is a real PDF/EPUB (not a login or paywall page).
public struct LinkDownloader: Sendable {
    public static let maxBytes: Int64 = 200 * 1024 * 1024
    let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public enum FileKind: Sendable { case pdf, epub }

    /// Validates a downloaded file on disk. Throws `.paywalled` for HTML and `.notAPaper` for other junk.
    public static func validate(fileURL: URL, contentType: String?, publisherURL: URL?) throws -> FileKind {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        if size > maxBytes { throw LinkImportError.tooLarge }
        guard size > 0, let handle = try? FileHandle(forReadingFrom: fileURL) else { throw LinkImportError.notAPaper }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 1024)) ?? Data()
        // PDF header may be preceded by a few junk bytes; spec allows within first 1024.
        if head.range(of: Data("%PDF-".utf8)) != nil { return .pdf }
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]), (contentType ?? "").contains("epub") || fileURL.pathExtension.lowercased() == "epub" {
            return .epub
        }
        let lower = String(decoding: head, as: UTF8.self).lowercased()
        if (contentType ?? "").lowercased().contains("html") || lower.contains("<html") || lower.contains("<!doctype") {
            throw LinkImportError.paywalled(publisherURL: publisherURL)
        }
        throw LinkImportError.notAPaper
    }

    /// Downloads to `directory/<name>.pdf|epub`. Returns the final file URL.
    public func download(_ candidate: DownloadCandidate, into directory: URL, publisherURL: URL?,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        var req = URLRequest(url: candidate.url)
        req.setValue("application/pdf,application/epub+zip,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue(LinkResolver.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 60
        let tmp: URL
        let resp: URLResponse
        do {
            (tmp, resp) = try await session.download(for: req)
        } catch let e as URLError where LinkResolver.isOffline(e) {
            throw LinkImportError.offline
        } catch {
            throw LinkImportError.network(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: tmp) }
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 404 || http.statusCode == 410 { throw LinkImportError.notFound }
            if http.statusCode == 401 || http.statusCode == 403 { throw LinkImportError.paywalled(publisherURL: publisherURL) }
            if !(200..<300).contains(http.statusCode) { throw LinkImportError.network("HTTP \(http.statusCode)") }
            if http.expectedContentLength > Self.maxBytes { throw LinkImportError.tooLarge }
        }
        let kind = try Self.validate(fileURL: tmp, contentType: (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type"),
                                     publisherURL: publisherURL)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = Self.safeName(candidate.name)
        let dest = directory.appendingPathComponent(safe).appendingPathExtension(kind == .pdf ? "pdf" : "epub")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        progress?(1)
        return dest
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?*\"<>|\n\r\t")
        let cleaned = s.unicodeScalars.map { bad.contains($0) ? "_" : Character($0) }
        let r = String(cleaned).trimmingCharacters(in: .whitespaces)
        return r.isEmpty ? "paper" : String(r.prefix(100))
    }
}

/// Resolve then download, trying each candidate in order.
public struct LinkImporter: Sendable {
    public enum Stage: Sendable { case resolving, downloading(String) }
    let resolver: LinkResolver
    let downloader: LinkDownloader

    public init(session: URLSession = .shared, mailto: String? = nil) {
        resolver = LinkResolver(session: session, mailto: mailto)
        downloader = LinkDownloader(session: session)
    }

    public init(resolver: LinkResolver, downloader: LinkDownloader) {
        self.resolver = resolver; self.downloader = downloader
    }

    public func fetch(_ text: String, into directory: URL,
                      onStage: @Sendable (Stage) -> Void = { _ in }) async throws -> URL {
        guard let target = LinkClassifier.classify(text) else { throw LinkImportError.notAPaper }
        onStage(.resolving)
        let res = try await resolver.resolve(target)
        if res.candidates.isEmpty { throw LinkImportError.paywalled(publisherURL: res.publisherURL) }
        var lastError: LinkImportError = .paywalled(publisherURL: res.publisherURL)
        for c in res.candidates {
            onStage(.downloading(c.url.host ?? ""))
            do {
                return try await downloader.download(c, into: directory, publisherURL: res.publisherURL)
            } catch let e as LinkImportError {
                if e == .offline { throw e }
                lastError = e
            }
        }
        if case .notAPaper = lastError { throw LinkImportError.paywalled(publisherURL: res.publisherURL) }
        if case .notFound = lastError { throw LinkImportError.paywalled(publisherURL: res.publisherURL) }
        throw lastError
    }
}
