import Foundation
import PaperModel
import SwiftSoup

public struct EPUBImporter: Sendable {
    public init() {}

    public func importBook(epubURL: URL, assetsDir: URL) async throws -> Paper {
        try Self.importBookSync(epubURL: epubURL, assetsDir: assetsDir)
    }

    private static func importBookSync(epubURL: URL, assetsDir: URL) throws -> Paper {
        let zip = try ZipReader(url: epubURL)
        let package = try EPUBPackage.parse(zip: zip)

        let fm = FileManager.default
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        let coverInfo = try extractCover(package: package, zip: zip, assetsDir: assetsDir)

        let converter = EPUBXHTMLConverter(
            package: package,
            zip: zip,
            assetsDir: assetsDir,
            coverArchivePath: coverInfo?.archivePath
        )
        let result = try converter.convertSpine()

        let fallbackTitle = epubURL.deletingPathExtension().lastPathComponent
        let title = (package.title?.isEmpty == false ? package.title! : nil)
            ?? (fallbackTitle.isEmpty ? "Untitled Book" : fallbackTitle)

        var paper = Paper(
            title: title,
            authors: package.authors,
            arxivID: nil,
            source: .epub,
            blocks: result.blocks,
            footnotes: result.footnotes
        )
        paper.coverImagePath = coverInfo?.relativePath
        paper.documentDate = package.date.flatMap(PaperDate.fromEPUBDate)
        return paper
    }

    // MARK: - Cover Extraction

    private struct CoverInfo {
        let relativePath: String
        let archivePath: String
    }

    private static func extractCover(
        package: EPUBPackage,
        zip: ZipReader,
        assetsDir: URL
    ) throws -> CoverInfo? {
        guard let coverImageArchivePath = findCoverImageArchivePath(package: package, zip: zip),
              let entry = zip.entry(at: coverImageArchivePath) else {
            return nil
        }

        let data = try zip.readData(for: entry)
        guard !data.isEmpty else { return nil }

        let ext = resolveCoverExtension(
            archivePath: entry.path,
            mediaType: package.manifestByPath[entry.path]?.mediaType
        )
        let fileName = "cover.\(ext)"
        let destURL = assetsDir.appendingPathComponent(fileName)
        try data.write(to: destURL, options: .atomic)
        return CoverInfo(relativePath: fileName, archivePath: entry.path)
    }

    private static func findCoverImageArchivePath(package: EPUBPackage, zip: ZipReader) -> String? {
        // 1. EPUB 3 manifest item with properties="cover-image"
        if let item = package.manifestByID.values.first(where: {
            $0.properties.contains("cover-image") && $0.isImage && zip.contains($0.archivePath)
        }) {
            return item.archivePath
        }

        // 2. EPUB 2 <meta name="cover" content="..."/>
        if let metaVal = package.coverMetaValue {
            if let item = package.manifestByID[metaVal] {
                if item.isImage && zip.contains(item.archivePath) {
                    return item.archivePath
                }
                if item.isXHTML, let found = firstImageInXHTML(at: item.archivePath, zip: zip) {
                    return found
                }
            }
            let resolvedFromOPF = EPUBPackage.resolveManifestPath(metaVal, relativeTo: package.opfPath, in: zip)
            if let item = package.manifestByPath[resolvedFromOPF] {
                if item.isImage && zip.contains(item.archivePath) {
                    return item.archivePath
                }
                if item.isXHTML, let found = firstImageInXHTML(at: item.archivePath, zip: zip) {
                    return found
                }
            }
            if zip.contains(resolvedFromOPF) && isImageFilename(resolvedFromOPF) {
                return resolvedFromOPF
            }
        }

        // 3. OPF <guide><reference type="cover" href="..."/></guide>
        if let guideCover = package.coverGuidePath {
            if isImageFilename(guideCover) && zip.contains(guideCover) {
                return guideCover
            }
            if let found = firstImageInXHTML(at: guideCover, zip: zip) {
                return found
            }
        }

        // 4. Heuristic: cover XHTML in spine/manifest, or cover image in manifest.
        for spineEntry in package.spine {
            let item = spineEntry.item
            if isCoverIdentifier(item.id) || isCoverFilename(item.archivePath) {
                if let found = firstImageInXHTML(at: item.archivePath, zip: zip) {
                    return found
                }
            }
        }

        if let imageItem = package.manifestByID.values.first(where: {
            $0.isImage && zip.contains($0.archivePath) && (isCoverIdentifier($0.id) || isCoverFilename($0.archivePath))
        }) {
            return imageItem.archivePath
        }

        return nil
    }

    private static func firstImageInXHTML(at archivePath: String, zip: ZipReader) -> String? {
        guard let xhtml = try? zip.readString(at: archivePath),
              let doc = try? SwiftSoup.parse(xhtml, "", Parser.xmlParser()) else {
            return nil
        }

        let all = (try? doc.getAllElements().array()) ?? []
        for el in all {
            let tag = EPUBPackage.localTagName(el)
            if tag == "img" {
                if let src = try? el.attr("src"), !src.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let resolved = EPUBPackage.resolveManifestPath(src, relativeTo: archivePath, in: zip)
                    if zip.contains(resolved) { return resolved }
                }
            } else if tag == "image" {
                let href = (try? el.attr("xlink:href"))
                    .flatMap { $0.isEmpty ? nil : $0 }
                    ?? (try? el.attr("href"))
                    ?? ""
                let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let resolved = EPUBPackage.resolveManifestPath(trimmed, relativeTo: archivePath, in: zip)
                    if zip.contains(resolved) { return resolved }
                }
            }
        }
        return nil
    }

    private static func resolveCoverExtension(archivePath: String, mediaType: String?) -> String {
        let ext = (archivePath as NSString).pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "gif", "webp"].contains(ext) {
            return ext
        }
        switch mediaType?.lowercased() {
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        default: return "jpg"
        }
    }

    private static func isImageFilename(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "gif", "webp", "bmp"].contains(ext)
    }

    private static func isCoverIdentifier(_ id: String) -> Bool {
        let lower = id.lowercased()
        return lower == "cover" || lower == "cover-image" || lower == "coverimage" || lower == "cover-page"
    }

    private static func isCoverFilename(_ path: String) -> Bool {
        let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return stem == "cover" || stem == "coverpage" || stem == "cover-page"
    }
}
