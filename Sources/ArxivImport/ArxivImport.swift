import Foundation
import PaperModel
import SwiftSoup

/// Imports papers from arXiv HTML (`https://arxiv.org/html/<id>`).
public struct ArxivImporter: PaperImporter {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Detects a bare arXiv ID (without version suffix) from filename, PDF metadata, or page-1 text.
    public static func detectArxivID(pdfURL: URL) -> String? {
        ArxivIDDetector.detect(pdfURL: pdfURL)
    }

    /// Detects the arXiv ID for `pdfURL` and imports its arXiv HTML, throwing `ImportError.notArxiv` if none is found.
    public func importPaper(pdfURL: URL, assetsDir: URL) async throws -> Paper {
        guard let arxivID = Self.detectArxivID(pdfURL: pdfURL) else {
            throw ImportError.notArxiv
        }
        return try await importPaper(arxivID: arxivID, assetsDir: assetsDir)
    }

    /// Fetches `https://arxiv.org/html/<id>`, parses LaTeXML HTML, downloads figure/table images into `assetsDir/img/`,
    /// and rewrites image paths to relative paths (e.g. `"img/fig1.png"`).
    public func importPaper(arxivID: String, assetsDir: URL) async throws -> Paper {
        let bareID = ArxivIDDetector.stripVersion(arxivID)
        guard !bareID.isEmpty,
              let url = URL(string: "https://arxiv.org/html/\(bareID)") else {
            throw ImportError.notArxiv
        }

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            throw ImportError.network(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 || http.statusCode == 410 {
                throw ImportError.htmlUnavailable("No arXiv HTML available for \(bareID) (HTTP \(http.statusCode))")
            }
            if http.statusCode >= 400 {
                throw ImportError.network("HTTP \(http.statusCode) for \(url.absoluteString)")
            }
        }

        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ImportError.htmlUnavailable("Empty response for \(bareID)")
        }

        if isHTMLUnavailablePage(html) {
            throw ImportError.htmlUnavailable("arXiv HTML is unavailable for \(bareID)")
        }

        let effectiveBaseURL = response.url ?? url
        var paper = try Self.parse(html: html, baseURL: effectiveBaseURL, arxivID: bareID)
        paper = try await downloadAndRewriteAssets(in: paper, assetsDir: assetsDir)
        return paper
    }

    /// Pure HTML parser (no network). Leaves image paths as absolute URLs resolved against `baseURL`.
    public static func parse(html: String, baseURL: URL, arxivID: String) throws -> Paper {
        try LaTeXMLParser.parse(html: html, baseURL: baseURL, arxivID: ArxivIDDetector.stripVersion(arxivID))
    }

    // MARK: - Private helpers

    private func isHTMLUnavailablePage(_ html: String) -> Bool {
        let lower = html.lowercased()
        let hasLaTeXML = lower.contains("ltx_document") || lower.contains("ltx_title_document")
        if hasLaTeXML { return false }
        return lower.contains("html is not available") || lower.contains("no html")
    }

    private func downloadAndRewriteAssets(in paper: Paper, assetsDir: URL) async throws -> Paper {
        var updated = paper
        let imgDir = assetsDir.appendingPathComponent("img", isDirectory: true)
        var urlToRelativePath: [String: String] = [:]
        var usedFilenames: Set<String> = []
        var createdImgDir = false

        func ensureImgDir() throws {
            if !createdImgDir {
                try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
                createdImgDir = true
            }
        }

        func uniqueFilename(for remoteURL: URL, index: Int) -> String {
            let rawName = remoteURL.lastPathComponent
            let sanitized = rawName.isEmpty || rawName == "/" ? "asset_\(index).png" : rawName
            if usedFilenames.insert(sanitized).inserted {
                return sanitized
            }
            let ext = (sanitized as NSString).pathExtension
            let stem = (sanitized as NSString).deletingPathExtension
            var counter = 2
            while true {
                let candidate = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
                if usedFilenames.insert(candidate).inserted {
                    return candidate
                }
                counter += 1
            }
        }

        var assetIndex = 0
        func localize(_ pathString: String) async throws -> String {
            if let existing = urlToRelativePath[pathString] {
                return existing
            }
            guard let remoteURL = URL(string: pathString),
                  let scheme = remoteURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return pathString
            }

            assetIndex += 1
            do {
                let (data, response) = try await session.data(from: remoteURL)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    return pathString
                }
                guard !data.isEmpty else { return pathString }
                try ensureImgDir()
                let fileName = uniqueFilename(for: remoteURL, index: assetIndex)
                let destURL = imgDir.appendingPathComponent(fileName)
                try data.write(to: destURL, options: .atomic)
                let relative = "img/\(fileName)"
                urlToRelativePath[pathString] = relative
                return relative
            } catch {
                // Keep remote path if individual asset fetch fails, rather than failing whole paper import.
                return pathString
            }
        }

        for i in updated.blocks.indices {
            switch updated.blocks[i].kind {
            case .figure(var figure):
                var rewritten: [String] = []
                for path in figure.imagePaths {
                    rewritten.append(try await localize(path))
                }
                figure.imagePaths = rewritten
                updated.blocks[i].kind = .figure(figure)
            case .table(var table):
                if let imgPath = table.imagePath {
                    table.imagePath = try await localize(imgPath)
                    updated.blocks[i].kind = .table(table)
                }
            case .equation(var eq):
                if let imgPath = eq.imagePath {
                    eq.imagePath = try await localize(imgPath)
                    updated.blocks[i].kind = .equation(eq)
                }
            default:
                break
            }
        }

        return updated
    }
}
