import Foundation
import PaperModel
import SwiftSoup

struct EPUBPackage {
    struct ManifestItem {
        let id: String
        let archivePath: String
        let rawHref: String
        let mediaType: String
        let properties: Set<String>

        var isXHTML: Bool {
            let mt = mediaType.lowercased()
            if mt == "application/xhtml+xml" || mt == "text/html" || mt == "application/x-dtbook+xml" {
                return true
            }
            let ext = (archivePath as NSString).pathExtension.lowercased()
            return ext == "xhtml" || ext == "html" || ext == "htm"
        }

        var isImage: Bool {
            let mt = mediaType.lowercased()
            if mt.hasPrefix("image/") && mt != "image/svg+xml" {
                return true
            }
            let ext = (archivePath as NSString).pathExtension.lowercased()
            return ["jpg", "jpeg", "png", "gif", "webp", "bmp", "tiff", "tif"].contains(ext)
        }
    }

    struct SpineEntry {
        let idref: String
        let linear: Bool
        let item: ManifestItem
    }

    struct TOCEntry {
        let archivePath: String
        let fragment: String?
        let title: String
        let level: Int
    }

    let opfPath: String
    let title: String?
    let authors: [String]
    /// First `dc:date` in the package metadata, as written.
    let date: String?
    let manifestByID: [String: ManifestItem]
    let manifestByPath: [String: ManifestItem]
    let spine: [SpineEntry]
    let coverMetaValue: String?
    let coverGuidePath: String?
    let tocGuidePath: String?
    let titlePageGuidePath: String?
    let navPath: String?
    let ncxPath: String?
    let tocEntries: [TOCEntry]
    let tocByPath: [String: [TOCEntry]]

    private static let fontObfuscationAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#rc",
        "http://ns.adobe.com/pdf/enc#embedded",
    ]

    private static let fontExtensions: Set<String> = [
        "ttf", "otf", "woff", "woff2", "eot", "pfb", "pfm"
    ]

    private static let contentOrImageExtensions: Set<String> = [
        "xhtml", "html", "htm", "xml", "opf", "ncx", "svg",
        "jpg", "jpeg", "png", "gif", "webp"
    ]

    static func parse(zip: ZipReader) throws -> EPUBPackage {
        if zip.hasAnyEncryptedZipEntry {
            throw ImportError.parse("This EPUB is DRM-protected or encrypted and cannot be imported.")
        }

        let opfPath = try findOPFPath(zip: zip)
        let opfXML = try zip.readString(at: opfPath)
        let opfDoc = try SwiftSoup.parse(opfXML, "", Parser.xmlParser())

        var title: String?
        var date: String?
        var creators: [(id: String?, name: String, role: String?)] = []
        var refinesRoles: [String: String] = [:]
        var coverMetaValue: String?

        var manifestByID: [String: ManifestItem] = [:]
        var manifestByPath: [String: ManifestItem] = [:]
        var rawSpine: [(idref: String, linear: Bool)] = []
        var spineTOCAttr: String?

        var coverGuidePath: String?
        var tocGuidePath: String?
        var titlePageGuidePath: String?
        var navPath: String?
        var ncxPathFromMediaType: String?

        let allElements = (try? opfDoc.getAllElements().array()) ?? []
        for el in allElements {
            let local = localTagName(el)
            switch local {
            case "title":
                if title == nil, isUnderMetadata(el) {
                    let candidate = normalizeText((try? el.text()) ?? "")
                    if !candidate.isEmpty {
                        title = candidate
                    }
                }
            case "date":
                if date == nil, isUnderMetadata(el) {
                    let candidate = normalizeText((try? el.text()) ?? "")
                    if !candidate.isEmpty { date = candidate }
                }
            case "creator":
                if isUnderMetadata(el) {
                    let name = normalizeText((try? el.text()) ?? "")
                    if !name.isEmpty {
                        let idAttr = emptyToNil((try? el.attr("id")) ?? "")
                        let role = emptyToNil(attrCaseInsensitive(el, localName: "role") ?? "")?.lowercased()
                        creators.append((id: idAttr, name: name, role: role))
                    }
                }
            case "meta":
                if isUnderMetadata(el) {
                    let nameAttr = ((try? el.attr("name")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let contentAttr = ((try? el.attr("content")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if nameAttr == "cover" && !contentAttr.isEmpty && coverMetaValue == nil {
                        coverMetaValue = contentAttr
                    }
                    let propAttr = ((try? el.attr("property")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if propAttr == "role",
                       let refines = emptyToNil((try? el.attr("refines")) ?? "") {
                        let cleanRef = refines.hasPrefix("#") ? String(refines.dropFirst()) : refines
                        let roleText = normalizeText((try? el.text()) ?? "").lowercased()
                        if !roleText.isEmpty {
                            refinesRoles[cleanRef] = roleText
                        }
                    }
                }
            case "item":
                if isUnderParent(el, localName: "manifest") {
                    let id = ((try? el.attr("id")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawHref = ((try? el.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !id.isEmpty, !rawHref.isEmpty else { continue }
                    let mediaType = ((try? el.attr("media-type")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let propsRaw = (try? el.attr("properties")) ?? ""
                    let props = Set(propsRaw.split(whereSeparator: \.isWhitespace).map { String($0).lowercased() })
                    let resolvedPath = resolveManifestPath(rawHref, relativeTo: opfPath, in: zip)
                    let item = ManifestItem(
                        id: id,
                        archivePath: resolvedPath,
                        rawHref: rawHref,
                        mediaType: mediaType,
                        properties: props
                    )
                    manifestByID[id] = item
                    manifestByPath[resolvedPath] = item
                    if props.contains("nav") && navPath == nil {
                        navPath = resolvedPath
                    }
                    if mediaType.lowercased() == "application/x-dtbncx+xml" && ncxPathFromMediaType == nil {
                        ncxPathFromMediaType = resolvedPath
                    }
                }
            case "spine":
                let toc = emptyToNil((try? el.attr("toc")) ?? "")
                if spineTOCAttr == nil { spineTOCAttr = toc }
            case "itemref":
                if isUnderParent(el, localName: "spine") {
                    let idref = ((try? el.attr("idref")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !idref.isEmpty else { continue }
                    let linearAttr = ((try? el.attr("linear")) ?? "yes").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    rawSpine.append((idref: idref, linear: linearAttr != "no"))
                }
            case "reference":
                if isUnderParent(el, localName: "guide") {
                    let refType = ((try? el.attr("type")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let href = ((try? el.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !href.isEmpty else { continue }
                    let resolved = resolveManifestPath(href, relativeTo: opfPath, in: zip)
                    if refType == "cover" && coverGuidePath == nil {
                        coverGuidePath = resolved
                    } else if refType == "toc" && tocGuidePath == nil {
                        tocGuidePath = resolved
                    } else if (refType == "title-page" || refType == "titlepage") && titlePageGuidePath == nil {
                        titlePageGuidePath = resolved
                    }
                }
            default:
                break
            }
        }

        try verifyNotDRMProtected(zip: zip, manifestByPath: manifestByPath)

        let authors = resolveAuthors(creators: creators, refinesRoles: refinesRoles)

        var spine: [SpineEntry] = []
        spine.reserveCapacity(rawSpine.count)
        for entry in rawSpine {
            if let item = manifestByID[entry.idref] {
                spine.append(SpineEntry(idref: entry.idref, linear: entry.linear, item: item))
            }
        }

        let ncxPath: String? = spineTOCAttr.flatMap { manifestByID[$0]?.archivePath } ?? ncxPathFromMediaType

        var tocEntries: [TOCEntry] = []
        if let navPath, zip.contains(navPath) {
            tocEntries = parseNavTOC(zip: zip, navPath: navPath)
        }
        if tocEntries.isEmpty, let ncxPath, zip.contains(ncxPath) {
            tocEntries = parseNCXTOC(zip: zip, ncxPath: ncxPath)
        }

        var tocByPath: [String: [TOCEntry]] = [:]
        for entry in tocEntries {
            tocByPath[entry.archivePath, default: []].append(entry)
        }

        return EPUBPackage(
            opfPath: opfPath,
            title: title,
            authors: authors,
            date: date,
            manifestByID: manifestByID,
            manifestByPath: manifestByPath,
            spine: spine,
            coverMetaValue: coverMetaValue,
            coverGuidePath: coverGuidePath,
            tocGuidePath: tocGuidePath,
            titlePageGuidePath: titlePageGuidePath,
            navPath: navPath,
            ncxPath: ncxPath,
            tocEntries: tocEntries,
            tocByPath: tocByPath
        )
    }

    // MARK: - Container & OPF Discovery

    private static func findOPFPath(zip: ZipReader) throws -> String {
        if let containerEntry = zip.entry(at: "META-INF/container.xml") {
            let xml = try zip.readString(at: containerEntry.path)
            let doc = try SwiftSoup.parse(xml, "", Parser.xmlParser())
            let rootfiles = ((try? doc.getAllElements().array()) ?? []).filter { localTagName($0) == "rootfile" }

            // Prefer explicit OPF media-type, then fall back to first rootfile.
            let ordered = rootfiles.sorted { lhs, rhs in
                let lm = ((try? lhs.attr("media-type")) ?? "").lowercased() == "application/oebps-package+xml"
                let rm = ((try? rhs.attr("media-type")) ?? "").lowercased() == "application/oebps-package+xml"
                if lm != rm { return lm }
                return false
            }

            for rf in ordered {
                let rawPath = ((try? rf.attr("full-path")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if rawPath.isEmpty { continue }
                if let entry = zip.entry(at: rawPath) {
                    return entry.path
                }
                if let decoded = rawPath.removingPercentEncoding, let entry = zip.entry(at: decoded) {
                    return entry.path
                }
            }
        }

        // Fallback: scan archive for an .opf file.
        if let opf = zip.allFilePaths.first(where: { $0.lowercased().hasSuffix(".opf") }) {
            return opf
        }

        throw ImportError.parse("Invalid EPUB: missing META-INF/container.xml or OPF package file.")
    }

    // MARK: - DRM Detection

    private static func verifyNotDRMProtected(zip: ZipReader, manifestByPath: [String: ManifestItem]) throws {
        guard let encEntry = zip.entry(at: "META-INF/encryption.xml") else {
            return
        }

        let xml = try zip.readString(at: encEntry.path)
        let doc = try SwiftSoup.parse(xml, "", Parser.xmlParser())
        let elements = (try? doc.getAllElements().array()) ?? []

        let encryptedDataNodes = elements.filter { localTagName($0) == "encrypteddata" }
        var hasEncryptedContent = false

        for encNode in encryptedDataNodes {
            let subElements = (try? encNode.getAllElements().array()) ?? []
            let algorithm = subElements
                .first { localTagName($0) == "encryptionmethod" }
                .flatMap { try? $0.attr("Algorithm") }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""

            let cipherURI = subElements
                .first { localTagName($0) == "cipherreference" }
                .flatMap { try? $0.attr("URI") }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            let normURI = ZipReader.normalizePath(cipherURI.removingPercentEncoding ?? cipherURI)
            let ext = (normURI as NSString).pathExtension.lowercased()

            let isFontObfuscationAlgo = fontObfuscationAlgorithms.contains(algorithm)
            let isFontResource: Bool = {
                if fontExtensions.contains(ext) { return true }
                if let item = manifestByPath[normURI] {
                    let mt = item.mediaType.lowercased()
                    if mt.contains("font") || mt == "application/vnd.ms-opentype" {
                        return true
                    }
                }
                return false
            }()

            if isFontObfuscationAlgo && !contentOrImageExtensions.contains(ext) {
                // Standard IDPF / Adobe font obfuscation — safe to ignore obfuscated fonts.
                continue
            }
            if isFontObfuscationAlgo && isFontResource {
                continue
            }

            hasEncryptedContent = true
            break
        }

        if hasEncryptedContent {
            throw ImportError.parse("This EPUB is DRM-protected and cannot be imported.")
        }

        if zip.contains("META-INF/rights.xml") && !encryptedDataNodes.isEmpty && hasEncryptedContent {
            throw ImportError.parse("This EPUB is DRM-protected and cannot be imported.")
        }
    }

    // MARK: - TOC Parsing (EPUB3 Nav & EPUB2 NCX)

    private static func parseNavTOC(zip: ZipReader, navPath: String) -> [TOCEntry] {
        guard let xhtml = try? zip.readString(at: navPath),
              let doc = try? SwiftSoup.parse(xhtml, "", Parser.xmlParser()) else {
            return []
        }

        let navs = ((try? doc.getAllElements().array()) ?? []).filter { localTagName($0) == "nav" }
        let tocNav = navs.first { el in
            let epubType = (attrCaseInsensitive(el, localName: "type") ?? "").lowercased()
            let role = ((try? el.attr("role")) ?? "").lowercased()
            return epubType.split(whereSeparator: \.isWhitespace).contains("toc") || role == "doc-toc"
        } ?? navs.first

        guard let tocNav,
              let rootOL = tocNav.children().array().first(where: { localTagName($0) == "ol" }) else {
            return []
        }

        var result: [TOCEntry] = []
        collectNavList(rootOL, level: 1, basePath: navPath, zip: zip, into: &result)
        return result
    }

    private static func collectNavList(
        _ ol: Element,
        level: Int,
        basePath: String,
        zip: ZipReader,
        into result: inout [TOCEntry]
    ) {
        for li in ol.children().array() where localTagName(li) == "li" {
            if let anchor = li.children().array().first(where: { localTagName($0) == "a" || localTagName($0) == "span" }) {
                let title = normalizeText((try? anchor.text()) ?? "")
                let href = ((try? anchor.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, !href.isEmpty {
                    let (targetPath, fragment) = resolveLinkTarget(href, relativeTo: basePath, zip: zip)
                    result.append(TOCEntry(archivePath: targetPath, fragment: fragment, title: title, level: level))
                }
            }
            for child in li.children().array() where localTagName(child) == "ol" {
                collectNavList(child, level: level + 1, basePath: basePath, zip: zip, into: &result)
            }
        }
    }

    private static func parseNCXTOC(zip: ZipReader, ncxPath: String) -> [TOCEntry] {
        guard let xml = try? zip.readString(at: ncxPath),
              let doc = try? SwiftSoup.parse(xml, "", Parser.xmlParser()) else {
            return []
        }

        let all = (try? doc.getAllElements().array()) ?? []
        guard let navMap = all.first(where: { localTagName($0) == "navmap" }) else {
            return []
        }

        var result: [TOCEntry] = []
        collectNavPoints(in: navMap, level: 1, basePath: ncxPath, zip: zip, into: &result)
        return result
    }

    private static func collectNavPoints(
        in container: Element,
        level: Int,
        basePath: String,
        zip: ZipReader,
        into result: inout [TOCEntry]
    ) {
        for child in container.children().array() where localTagName(child) == "navpoint" {
            let children = child.children().array()
            let labelText: String = children
                .first { localTagName($0) == "navlabel" }
                .flatMap { navLabel in
                    navLabel.children().array().first { localTagName($0) == "text" }
                }
                .flatMap { try? $0.text() }
                .map(normalizeText) ?? ""

            let srcAttr: String = children
                .first { localTagName($0) == "content" }
                .flatMap { try? $0.attr("src") }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if !labelText.isEmpty, !srcAttr.isEmpty {
                let (targetPath, fragment) = resolveLinkTarget(srcAttr, relativeTo: basePath, zip: zip)
                result.append(TOCEntry(archivePath: targetPath, fragment: fragment, title: labelText, level: level))
            }

            collectNavPoints(in: child, level: level + 1, basePath: basePath, zip: zip, into: &result)
        }
    }

    // MARK: - Path & Attribute Helpers

    static func resolveLinkTarget(_ href: String, relativeTo basePath: String, zip: ZipReader) -> (path: String, fragment: String?) {
        let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = parts.first.map(String.init) ?? ""
        let rawFragment = parts.count > 1 ? String(parts[1]) : nil
        let fragment = rawFragment.flatMap { frag -> String? in
            let decoded = frag.removingPercentEncoding ?? frag
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        let resolvedPath: String
        if rawPath.isEmpty {
            resolvedPath = basePath
        } else {
            resolvedPath = resolveManifestPath(rawPath, relativeTo: basePath, in: zip)
        }
        return (resolvedPath, fragment)
    }

    static func resolveManifestPath(_ rawHref: String, relativeTo baseFile: String, in zip: ZipReader) -> String {
        let candidate = ZipReader.resolvePath(rawHref, relativeTo: baseFile)
        if let entry = zip.entry(at: candidate) {
            return entry.path
        }
        if let decoded = candidate.removingPercentEncoding {
            let normDecoded = ZipReader.normalizePath(decoded)
            if let entry = zip.entry(at: normDecoded) {
                return entry.path
            }
            return normDecoded
        }
        return candidate
    }

    private static func resolveAuthors(
        creators: [(id: String?, name: String, role: String?)],
        refinesRoles: [String: String]
    ) -> [String] {
        var resolved: [(name: String, role: String?)] = creators.map { c in
            let r = c.role ?? c.id.flatMap { refinesRoles[$0] }
            return (c.name, r)
        }

        // If explicit `aut` creators exist, keep only `aut` (or unspecified role) to drop editors/illustrators/translators.
        if resolved.contains(where: { $0.role == "aut" }) {
            resolved = resolved.filter { $0.role == nil || $0.role == "aut" }
        }

        var unique: [String] = []
        var seen: Set<String> = []
        for entry in resolved {
            if seen.insert(entry.name).inserted {
                unique.append(entry.name)
            }
        }
        return unique
    }

    static func localTagName(_ element: Element) -> String {
        let raw = element.tagName()
        if let colon = raw.lastIndex(of: ":") {
            return raw[raw.index(after: colon)...].lowercased()
        }
        return raw.lowercased()
    }

    static func attrCaseInsensitive(_ element: Element, localName: String) -> String? {
        guard let attrs = element.getAttributes() else { return nil }
        for attr in attrs {
            let key = attr.getKey()
            let local: String
            if let colon = key.lastIndex(of: ":") {
                local = String(key[key.index(after: colon)...])
            } else {
                local = key
            }
            if local.lowercased() == localName {
                return attr.getValue()
            }
        }
        return nil
    }

    private static func isUnderMetadata(_ element: Element) -> Bool {
        var cur = element.parent()
        while let p = cur {
            if localTagName(p) == "metadata" { return true }
            cur = p.parent()
        }
        return false
    }

    private static func isUnderParent(_ element: Element, localName: String) -> Bool {
        guard let parent = element.parent() else { return false }
        return localTagName(parent) == localName
    }

    private static func emptyToNil(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizeText(_ s: String) -> String {
        EPUBTextNormalizer.normalizeDisplayText(s)
    }
}
