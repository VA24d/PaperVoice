import ArxivImport
import Foundation
import PaperModel
import SwiftSoup

final class EPUBXHTMLConverter {
    struct Output {
        let blocks: [Block]
        let footnotes: [Footnote]
    }

    private let package: EPUBPackage
    private let zip: ZipReader
    private let assetsDir: URL
    private let coverArchivePath: String?

    private var blocks: [Block] = []
    private var rawHeadingLevels: [Int: Int] = [:] // block index -> raw HTML/TOC level
    private var crossRefTargetBlockIDs: Set<String> = []

    private var currentRole: BlockRole = .body
    private var referencesHeadingLevel: Int?

    // Cross-ref & anchor tracking
    private var anchorToBlockID: [String: String] = [:]
    private var fileFirstHeadingID: [String: String] = [:]
    private var pendingAnchorKeys: [String] = []

    // Footnote tracking
    private var footnoteDefinitions: [String: [Inline]] = [:] // "archivePath#id" -> inlines
    private var resolvedFootnotes: [Footnote] = []
    private var footnoteKeyToID: [String: String] = [:]

    // Image asset deduplication
    private var imageArchiveToRelPath: [String: String] = [:]
    private var usedImageFilenames: Set<String> = []
    private var createdImgDir = false

    // TOC heading synthesis
    private var pendingTOCHeading: (title: String, level: Int)?
    private var tocByFragmentKey: [String: EPUBPackage.TOCEntry] = [:]

    // Current file context
    private var currentArchivePath: String = ""
    private var currentIsCoverPage: Bool = false

    private static let blockTagNames: Set<String> = [
        "address", "article", "aside", "blockquote", "dd", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hgroup", "hr", "img", "li", "main", "nav", "ol",
        "p", "pre", "section", "svg", "table", "ul"
    ]

    private static let skippedTags: Set<String> = [
        "head", "script", "style", "noscript", "link", "meta", "title", "nav"
    ]

    private static let skippedEpubTypesOrRoles: Set<String> = [
        "pagebreak", "doc-pagebreak",
        "toc", "doc-toc",
        "page-list", "doc-pagelist",
        "landmarks", "loi", "lot",
        "doc-pageheader", "doc-pagefooter",
        "running-header", "running-footer"
    ]

    private static let skippedClassTokens: Set<String> = [
        "pagebreak", "page-break", "pagenum", "page-num", "page_num",
        "pagenumber", "page-number", "running-header", "runningheader",
        "running-footer", "runningfooter", "page-header", "pageheader",
        "page-footer", "pagefooter"
    ]

    init(
        package: EPUBPackage,
        zip: ZipReader,
        assetsDir: URL,
        coverArchivePath: String?
    ) {
        self.package = package
        self.zip = zip
        self.assetsDir = assetsDir
        self.coverArchivePath = coverArchivePath

        for entry in package.tocEntries {
            if let frag = entry.fragment {
                let key = "\(entry.archivePath)#\(frag)"
                if tocByFragmentKey[key] == nil {
                    tocByFragmentKey[key] = entry
                }
            }
        }
    }

    func convertSpine() throws -> Output {
        var hasEnteredMainBody = false

        for spineEntry in package.spine {
            let item = spineEntry.item
            guard item.isXHTML else { continue }
            if item.properties.contains("nav") || item.archivePath == package.navPath {
                continue
            }
            guard zip.contains(item.archivePath) else { continue }

            let xhtml = try zip.readString(at: item.archivePath)
            let doc = try SwiftSoup.parse(xhtml, "", Parser.xmlParser())

            guard let body = findBody(in: doc) else { continue }

            if shouldSkipEntireDocument(item: item, body: body) {
                continue
            }

            currentArchivePath = item.archivePath
            currentIsCoverPage = isCoverPage(item: item, body: body)
            pendingAnchorKeys.removeAll(keepingCapacity: true)
            pendingTOCHeading = nil

            let docRole = determineDocumentRole(
                item: item,
                body: body,
                hasEnteredMainBody: hasEnteredMainBody
            )
            if currentIsCoverPage && coverArchivePath != nil && isCoverOnlyDocument(body: body) {
                continue
            }

            if docRole == .body || docRole == .references || docRole == .appendix {
                hasEnteredMainBody = true
            }
            currentRole = docRole

            // Register body id if present
            let bodyID = emptyToNil((try? body.attr("id")) ?? "")
            if let bodyID {
                pendingAnchorKeys.append("\(currentArchivePath)#\(bodyID)")
            }

            // Queue file-level TOC heading if XHTML lacks h1/h2 and TOC has an entry for this file
            if docRole != .front,
               !containsTopLevelHeading(in: body),
               let fileTOC = firstNonBoilerplateFileTOC(for: item.archivePath) {
                pendingTOCHeading = (title: fileTOC.title, level: fileTOC.level)
            }

            try processContainerChildren(body)
        }

        normalizeHeadingLevels()
        resolveFootnotesAndCrossRefs()

        return Output(blocks: blocks, footnotes: resolvedFootnotes)
    }

    // MARK: - Document-Level Checks

    private func findBody(in doc: Document) -> Element? {
        if let b = doc.body() { return b }
        let all = (try? doc.getAllElements().array()) ?? []
        return all.first { EPUBPackage.localTagName($0) == "body" }
            ?? all.first { EPUBPackage.localTagName($0) == "html" }
    }

    private func shouldSkipEntireDocument(item: EPUBPackage.ManifestItem, body: Element) -> Bool {
        let epubTypes = epubTypeAndRoleTokens(body)
        if epubTypes.contains("toc") || epubTypes.contains("doc-toc") || epubTypes.contains("page-list") || epubTypes.contains("doc-pagelist") {
            return true
        }
        if item.archivePath == package.tocGuidePath {
            // Skip guide TOC pages that are mostly navigation links.
            let links = (try? body.select("a[href]").array().count) ?? 0
            if links >= 4 {
                return true
            }
        }
        return false
    }

    private func isCoverPage(item: EPUBPackage.ManifestItem, body: Element) -> Bool {
        if item.archivePath == package.coverGuidePath { return true }
        if epubTypeAndRoleTokens(body).contains("cover") { return true }
        let lowerID = item.id.lowercased()
        let stem = ((item.archivePath as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return lowerID == "cover" || lowerID == "coverpage" || stem == "cover" || stem == "coverpage"
    }

    private func isCoverOnlyDocument(body: Element) -> Bool {
        let text = EPUBTextNormalizer.normalizeDisplayText((try? body.text()) ?? "")
        return text.isEmpty
    }

    private func determineDocumentRole(
        item: EPUBPackage.ManifestItem,
        body: Element,
        hasEnteredMainBody: Bool
    ) -> BlockRole {
        let types = epubTypeAndRoleTokens(body)
        if types.contains("appendix") || types.contains("doc-appendix") {
            return .appendix
        }
        if types.contains("bibliography") || types.contains("doc-bibliography") {
            return .references
        }
        if types.contains("acknowledgments") || types.contains("acknowledgements") || types.contains("doc-acknowledgments") {
            return .acknowledgements
        }
        if types.contains("abstract") || types.contains("doc-abstract") {
            return .abstract
        }
        if types.contains("titlepage") || types.contains("halftitlepage") || types.contains("frontmatter")
            || types.contains("copyright-page") || types.contains("colophon") || types.contains("dedication")
            || types.contains("cover") {
            return .front
        }

        if item.archivePath == package.titlePageGuidePath {
            return .front
        }

        if !hasEnteredMainBody {
            let stem = ((item.archivePath as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
            let idLower = item.id.lowercased()
            let frontKeywords = ["titlepage", "title-page", "title_page", "halftitle", "frontmatter", "copyright", "colophon"]
            if frontKeywords.contains(where: { stem.contains($0) || idLower.contains($0) }) {
                return .front
            }
        }

        if currentRole == .appendix {
            return .appendix
        }
        if currentRole == .references {
            // Reset from references to body on a new spine file unless it's explicitly references.
            return .body
        }
        return .body
    }

    private func containsTopLevelHeading(in root: Element) -> Bool {
        var stack: [Element] = root.children().array().reversed()
        var inspected = 0
        while let el = stack.popLast(), inspected < 200 {
            inspected += 1
            if isSkippedElement(el) { continue }
            let tag = EPUBPackage.localTagName(el)
            if tag == "h1" || tag == "h2" {
                let text = EPUBTextNormalizer.normalizeDisplayText((try? el.text()) ?? "")
                if !text.isEmpty { return true }
            }
            for child in el.children().array().reversed() {
                stack.append(child)
            }
        }
        return false
    }

    private func firstNonBoilerplateFileTOC(for archivePath: String) -> EPUBPackage.TOCEntry? {
        guard let entries = package.tocByPath[archivePath] else { return nil }
        for entry in entries where entry.fragment == nil {
            let lower = entry.title.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".:")))
            if ["cover", "title page", "table of contents", "contents", "copyright"].contains(lower) {
                continue
            }
            return entry
        }
        return nil
    }

    // MARK: - Block Traversal

    private func processContainerChildren(_ container: Element) throws {
        var inlineBuffer: [Node] = []

        func flushInlineBuffer() throws {
            guard !inlineBuffer.isEmpty else { return }
            let nodes = inlineBuffer
            inlineBuffer.removeAll(keepingCapacity: true)
            let inlines = parseInlineNodes(nodes, style: [])
            guard !inlines.isEmpty,
                  !inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return
            }
            emitBlock(.paragraph(inlines), role: currentRole, sourceElement: nil, isCrossRefTarget: false)
        }

        for child in container.getChildNodes() {
            if let el = child as? Element {
                if isBlockLikeElement(el) {
                    try flushInlineBuffer()
                    try processElement(el)
                } else if !isSkippedElement(el) {
                    if let id = emptyToNil((try? el.attr("id")) ?? "") ?? emptyToNil((try? el.attr("name")) ?? "") {
                        pendingAnchorKeys.append("\(currentArchivePath)#\(id)")
                    }
                    // Empty inline anchor/span leaves no text; check fragment TOC.
                    if let id = emptyToNil((try? el.attr("id")) ?? ""),
                       let toc = tocByFragmentKey["\(currentArchivePath)#\(id)"],
                       pendingTOCHeading == nil {
                        pendingTOCHeading = (title: toc.title, level: toc.level)
                    }
                    inlineBuffer.append(el)
                }
            } else {
                inlineBuffer.append(child)
            }
        }

        try flushInlineBuffer()
    }

    private func processElement(_ element: Element) throws {
        if isSkippedElement(element) {
            return
        }

        let tag = EPUBPackage.localTagName(element)
        let elID = emptyToNil((try? element.attr("id")) ?? "") ?? emptyToNil((try? element.attr("name")) ?? "")

        // Check if this element is a footnote container or single footnote definition.
        if isFootnoteDefinitionElement(element) {
            captureFootnoteDefinition(element, id: elID)
            return
        }
        if isFootnoteCollectionElement(element) {
            captureFootnoteCollection(element)
            return
        }

        // Check section-level epub:type role overrides
        let savedRole = currentRole
        var pushedSectionRole = false
        let types = epubTypeAndRoleTokens(element)
        if tag == "section" || tag == "div" || tag == "aside" {
            if types.contains("titlepage") || types.contains("halftitlepage") || types.contains("frontmatter")
                || types.contains("copyright-page") || types.contains("colophon") || types.contains("dedication") {
                currentRole = .front
                pushedSectionRole = true
            } else if types.contains("bibliography") || types.contains("doc-bibliography") {
                currentRole = .references
                pushedSectionRole = true
            } else if types.contains("appendix") || types.contains("doc-appendix") {
                currentRole = .appendix
            } else if types.contains("acknowledgments") || types.contains("acknowledgements") || types.contains("doc-acknowledgments") {
                currentRole = .acknowledgements
                pushedSectionRole = true
            } else if types.contains("abstract") || types.contains("doc-abstract") {
                currentRole = .abstract
                pushedSectionRole = true
            }
        }
        defer {
            if pushedSectionRole && currentRole != .appendix {
                currentRole = savedRole
            }
        }

        // Fragment TOC check
        if let elID, let toc = tocByFragmentKey["\(currentArchivePath)#\(elID)"] {
            if !startsWithHeading(element) && pendingTOCHeading == nil {
                pendingTOCHeading = (title: toc.title, level: toc.level)
            }
        }

        switch tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            try processHeading(element, tag: tag)
        case "p":
            try processParagraph(element)
        case "ul", "ol":
            try processList(element, ordered: tag == "ol")
        case "dl":
            try processDefinitionList(element)
        case "table":
            try processTable(element, captionLabel: nil, captionInlines: nil, outerElement: element)
        case "figure":
            try processFigure(element)
        case "pre":
            try processCode(element, caption: nil, outerElement: element)
        case "img":
            try processStandaloneImage(element, caption: [], label: nil, sourceElement: element)
        case "svg":
            try processStandaloneSVG(element, caption: [], label: nil, sourceElement: element)
        case "math":
            try processStandaloneMath(element, sourceElement: element)
        case "hr":
            break
        default:
            if let elID {
                pendingAnchorKeys.append("\(currentArchivePath)#\(elID)")
            }
            try processContainerChildren(element)
        }
    }

    // MARK: - Headings & Roles

    private func processHeading(_ element: Element, tag: String) throws {
        let inlines = parseInlines(from: element)
        let text = EPUBTextNormalizer.normalizeDisplayText(inlines.displayText)
        guard !text.isEmpty else {
            if let id = emptyToNil((try? element.attr("id")) ?? "") {
                pendingAnchorKeys.append("\(currentArchivePath)#\(id)")
            }
            return
        }

        // XHTML heading supersedes any pending synthesized TOC heading.
        pendingTOCHeading = nil

        let rawLevel = Int(String(tag.dropFirst())) ?? 1
        updateRoleForHeading(text: text, rawLevel: rawLevel)

        let idx = blocks.count
        emitBlock(
            .heading(level: rawLevel, number: nil, text: text),
            role: currentRole,
            sourceElement: element,
            isCrossRefTarget: true
        )
        rawHeadingLevels[idx] = rawLevel
        if fileFirstHeadingID[currentArchivePath] == nil {
            fileFirstHeadingID[currentArchivePath] = blocks[idx].id
        }
    }

    private func updateRoleForHeading(text: String, rawLevel: Int) {
        let normalized = normalizeHeadingForRoleMatch(text)
        if normalized == "references" || normalized == "bibliography" || normalized == "works cited" {
            currentRole = .references
            referencesHeadingLevel = rawLevel
            return
        }
        if normalized == "appendix" || normalized == "appendices"
            || normalized.hasPrefix("appendix ") || normalized.hasPrefix("appendix:") {
            currentRole = .appendix
            referencesHeadingLevel = nil
            return
        }
        if normalized == "acknowledgements" || normalized == "acknowledgments" {
            if currentRole != .appendix {
                currentRole = .acknowledgements
            }
            return
        }
        if normalized == "abstract" {
            if currentRole != .appendix {
                currentRole = .abstract
            }
            return
        }

        // Regular heading
        if currentRole == .appendix {
            return // Stay appendix after an Appendix heading.
        }
        if currentRole == .references {
            if let refLvl = referencesHeadingLevel, rawLevel <= refLvl {
                currentRole = .body
                referencesHeadingLevel = nil
            }
            return
        }
        if currentRole == .abstract || currentRole == .acknowledgements {
            currentRole = .body
        }
    }

    private func normalizeHeadingForRoleMatch(_ text: String) -> String {
        var s = text.lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".:—–-")))
        // Strip leading numeric section prefix like "1. " or "12 "
        if let range = s.range(of: #"^(?:\d+(?:\.\d+)*|[ivxlcdm]+)\s*[\.\):]?\s+"#, options: .regularExpression) {
            let remainder = String(s[range.upperBound...])
            if !remainder.isEmpty {
                s = remainder
            }
        }
        return s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".:")))
    }

    private func startsWithHeading(_ element: Element) -> Bool {
        let tag = EPUBPackage.localTagName(element)
        if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(tag) { return true }
        for child in element.children().array() {
            if isSkippedElement(child) { continue }
            let ctag = EPUBPackage.localTagName(child)
            if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(ctag) {
                let text = EPUBTextNormalizer.normalizeDisplayText((try? child.text()) ?? "")
                if !text.isEmpty { return true }
            }
            if ["div", "section", "header", "hgroup"].contains(ctag) {
                if startsWithHeading(child) { return true }
            }
            break
        }
        return false
    }

    // MARK: - Paragraphs, Media, Math, Code

    private func processParagraph(_ element: Element) throws {
        // Check if paragraph only contains a single block math or image/svg.
        let nonTextChildren = element.children().array().filter { !isSkippedElement($0) }
        let rawTextWithoutMedia = textIgnoringMediaAndMath(element)

        if rawTextWithoutMedia.isEmpty {
            if let mathEl = nonTextChildren.first(where: { EPUBPackage.localTagName($0) == "math" }),
               nonTextChildren.count == 1 {
                try processStandaloneMath(mathEl, sourceElement: element)
                return
            }
            if let mediaResult = extractSingleParagraphMedia(in: element) {
                if !mediaResult.isEmpty {
                    emitBlock(.figure(Figure(label: nil, caption: [], imagePaths: mediaResult)), role: currentRole, sourceElement: element, isCrossRefTarget: true)
                }
                return
            }
        }

        // Check for embedded block images alongside text.
        var extractedImages: [String] = []
        let inlines = parseInlines(from: element, collectedImages: &extractedImages)
        let hasText = !inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if hasText {
            emitBlock(.paragraph(inlines), role: currentRole, sourceElement: element, isCrossRefTarget: false)
        }
        if !extractedImages.isEmpty {
            emitBlock(
                .figure(Figure(label: nil, caption: [], imagePaths: extractedImages)),
                role: currentRole,
                sourceElement: hasText ? nil : element,
                isCrossRefTarget: true
            )
        }
    }

    private func processStandaloneMath(_ mathEl: Element, sourceElement: Element) throws {
        let converted = MathMLConverter.convert(mathEl)
        guard (converted.latex?.isEmpty == false) || !converted.fallbackText.isEmpty else { return }
        let eq = Equation(
            latex: converted.latex,
            number: nil,
            imagePath: nil,
            rawText: converted.fallbackText.isEmpty ? nil : converted.fallbackText
        )
        emitBlock(.equation(eq), role: currentRole, sourceElement: sourceElement, isCrossRefTarget: true)
    }

    private func processStandaloneImage(
        _ imgEl: Element,
        caption: [Inline],
        label: String?,
        sourceElement: Element
    ) throws {
        guard let relPath = materializeImage(fromImg: imgEl) else { return }
        let fig = Figure(label: label, caption: caption, imagePaths: [relPath])
        emitBlock(.figure(fig), role: currentRole, sourceElement: sourceElement, isCrossRefTarget: true)
    }

    private func processStandaloneSVG(
        _ svgEl: Element,
        caption: [Inline],
        label: String?,
        sourceElement: Element
    ) throws {
        guard let relPath = materializeSimpleSVGImage(svgEl) else { return }
        let fig = Figure(label: label, caption: caption, imagePaths: [relPath])
        emitBlock(.figure(fig), role: currentRole, sourceElement: sourceElement, isCrossRefTarget: true)
    }

    private func processFigure(_ figureEl: Element) throws {
        let figcaptionEl = figureEl.children().array().first { EPUBPackage.localTagName($0) == "figcaption" }
        let (capLabel, capInlines) = parseCaption(figcaptionEl)

        // Check if figure wraps a table
        if let tableEl = figureEl.children().array().first(where: { EPUBPackage.localTagName($0) == "table" }) {
            try processTable(tableEl, captionLabel: capLabel, captionInlines: capInlines, outerElement: figureEl)
            return
        }

        // Check if figure wraps a code block
        if let preEl = figureEl.children().array().first(where: { EPUBPackage.localTagName($0) == "pre" }) {
            try processCode(preEl, caption: capInlines.isEmpty ? nil : capInlines, outerElement: figureEl)
            return
        }

        // Check if figure wraps a standalone math block
        if let mathEl = figureEl.children().array().first(where: { EPUBPackage.localTagName($0) == "math" }) {
            let converted = MathMLConverter.convert(mathEl)
            let eq = Equation(latex: converted.latex, number: capLabel, imagePath: nil, rawText: converted.fallbackText)
            emitBlock(.equation(eq), role: currentRole, sourceElement: figureEl, isCrossRefTarget: true)
            return
        }

        // Otherwise collect images / simple SVGs inside figure (outside figcaption).
        var imagePaths: [String] = []
        collectFigureImages(in: figureEl, excluding: figcaptionEl, into: &imagePaths)

        guard !imagePaths.isEmpty || !capInlines.isEmpty || capLabel != nil else { return }
        let fig = Figure(label: capLabel, caption: capInlines, imagePaths: imagePaths)
        emitBlock(.figure(fig), role: currentRole, sourceElement: figureEl, isCrossRefTarget: true)
    }

    private func collectFigureImages(in element: Element, excluding: Element?, into paths: inout [String]) {
        for child in element.children().array() {
            if let excluding, child == excluding { continue }
            if isSkippedElement(child) { continue }
            let tag = EPUBPackage.localTagName(child)
            if tag == "img" {
                if let rel = materializeImage(fromImg: child), !paths.contains(rel) {
                    paths.append(rel)
                }
            } else if tag == "svg" {
                if let rel = materializeSimpleSVGImage(child), !paths.contains(rel) {
                    paths.append(rel)
                }
            } else {
                collectFigureImages(in: child, excluding: excluding, into: &paths)
            }
        }
    }

    private func processCode(_ preEl: Element, caption: [Inline]?, outerElement: Element) throws {
        let raw = extractPreformattedText(preEl)
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        emitBlock(.code(caption: caption, text: trimmed), role: currentRole, sourceElement: outerElement, isCrossRefTarget: false)
    }

    private func extractPreformattedText(_ node: Node) -> String {
        if let tn = node as? TextNode {
            return tn.getWholeText()
        }
        guard let el = node as? Element else { return "" }
        if EPUBPackage.localTagName(el) == "br" { return "\n" }
        return el.getChildNodes().map { extractPreformattedText($0) }.joined()
    }

    // MARK: - Lists

    private func processList(_ listEl: Element, ordered: Bool) throws {
        var items: [[Inline]] = []
        for li in listEl.children().array() where EPUBPackage.localTagName(li) == "li" {
            if isSkippedElement(li) { continue }
            let inlines = parseListItem(li)
            if !inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                items.append(inlines)
            }
        }
        guard !items.isEmpty else { return }
        emitBlock(.list(ordered: ordered, items: items), role: currentRole, sourceElement: listEl, isCrossRefTarget: false)
    }

    private func processDefinitionList(_ dlEl: Element) throws {
        var items: [[Inline]] = []
        var currentTerm: [Inline]?
        for child in dlEl.children().array() {
            if isSkippedElement(child) { continue }
            let tag = EPUBPackage.localTagName(child)
            if tag == "dt" {
                if let term = currentTerm, !term.isEmpty {
                    items.append(term)
                }
                currentTerm = parseInlines(from: child)
            } else if tag == "dd" {
                let defInlines = parseInlines(from: child)
                if let term = currentTerm, !term.isEmpty {
                    var combined = term
                    if !defInlines.isEmpty {
                        combined.append(.text(": ", style: []))
                        combined.append(contentsOf: defInlines)
                    }
                    items.append(coalesceInlines(combined))
                    currentTerm = nil
                } else if !defInlines.isEmpty {
                    items.append(defInlines)
                }
            }
        }
        if let term = currentTerm, !term.isEmpty {
            items.append(term)
        }
        guard !items.isEmpty else { return }
        emitBlock(.list(ordered: false, items: items), role: currentRole, sourceElement: dlEl, isCrossRefTarget: false)
    }

    private func parseListItem(_ li: Element) -> [Inline] {
        var parts: [Inline] = []
        for child in li.getChildNodes() {
            if let el = child as? Element {
                if isSkippedElement(el) { continue }
                let tag = EPUBPackage.localTagName(el)
                if tag == "ul" || tag == "ol" {
                    for subLi in el.children().array() where EPUBPackage.localTagName(subLi) == "li" {
                        let sub = parseListItem(subLi)
                        if !sub.isEmpty {
                            if !parts.isEmpty { parts.append(.text(" ", style: [])) }
                            parts.append(contentsOf: sub)
                        }
                    }
                } else {
                    let sub = parseInlineNode(el, style: [])
                    if !sub.isEmpty {
                        if !parts.isEmpty && (tag == "p" || tag == "div") {
                            parts.append(.text(" ", style: []))
                        }
                        parts.append(contentsOf: sub)
                    }
                }
            } else {
                parts.append(contentsOf: parseInlineNode(child, style: []))
            }
        }
        return coalesceInlines(parts)
    }

    // MARK: - Tables

    private func processTable(
        _ tableEl: Element,
        captionLabel: String?,
        captionInlines: [Inline]?,
        outerElement: Element
    ) throws {
        var label = captionLabel
        var caption = captionInlines ?? []

        if caption.isEmpty && label == nil,
           let capEl = tableEl.children().array().first(where: { EPUBPackage.localTagName($0) == "caption" }) {
            let parsed = parseCaption(capEl)
            label = parsed.label
            caption = parsed.caption
        }

        var theadRows: [Element] = []
        var bodyRows: [Element] = []

        for child in tableEl.children().array() {
            let ctag = EPUBPackage.localTagName(child)
            if ctag == "thead" {
                theadRows.append(contentsOf: child.children().array().filter { EPUBPackage.localTagName($0) == "tr" })
            } else if ctag == "tbody" || ctag == "tfoot" {
                bodyRows.append(contentsOf: child.children().array().filter { EPUBPackage.localTagName($0) == "tr" })
            } else if ctag == "tr" {
                bodyRows.append(child)
            }
        }

        let allRows = theadRows + bodyRows
        guard !allRows.isEmpty else { return }

        var parsedRows: [[TableCell]] = []
        parsedRows.reserveCapacity(allRows.count)

        for tr in allRows {
            let cellElements = tr.children().array().filter {
                let t = EPUBPackage.localTagName($0)
                return t == "td" || t == "th"
            }
            guard !cellElements.isEmpty else { continue }
            let rowCells = cellElements.map { cell -> TableCell in
                let colSpan = max(1, Int((try? cell.attr("colspan")) ?? "") ?? 1)
                let rowSpan = max(1, Int((try? cell.attr("rowspan")) ?? "") ?? 1)
                let isTh = EPUBPackage.localTagName(cell) == "th"
                let content = parseInlines(from: cell)
                return TableCell(content: content, isHeader: isTh, colSpan: colSpan, rowSpan: rowSpan)
            }
            parsedRows.append(rowCells)
        }

        guard !parsedRows.isEmpty else { return }

        let headerCount: Int
        if !theadRows.isEmpty {
            headerCount = min(theadRows.count, parsedRows.count)
        } else {
            var leadingTh = 0
            for row in parsedRows {
                if !row.isEmpty && row.allSatisfy(\.isHeader) {
                    leadingTh += 1
                } else {
                    break
                }
            }
            headerCount = leadingTh
        }

        if headerCount > 0 {
            for r in 0 ..< headerCount {
                for c in 0 ..< parsedRows[r].count {
                    parsedRows[r][c].isHeader = true
                }
            }
        }

        let table = Table(
            label: label,
            caption: caption,
            rows: parsedRows,
            headerRowCount: headerCount,
            notes: [],
            imagePath: nil
        )
        emitBlock(.table(table), role: currentRole, sourceElement: outerElement, isCrossRefTarget: true)
    }

    // MARK: - Captions

    private func parseCaption(_ captionEl: Element?) -> (label: String?, caption: [Inline]) {
        guard let captionEl else { return (nil, []) }
        let inlines = parseInlines(from: captionEl)
        let text = inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return (nil, []) }

        // Split leading "Figure 1:" / "Table 2." label if present.
        if let range = text.range(of: #"^(?:Figure|Fig\.?|Table)\s+\d+(?:\.\d+)*(?:\s*[:.\-–—])?\s*"#, options: [.regularExpression, .caseInsensitive]) {
            let rawLabel = String(text[range])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ":.-–—")))
            let stripped = stripLeadingCharacters(range.upperBound.utf16Offset(in: text) - text.startIndex.utf16Offset(in: text), from: inlines)
            return (rawLabel.isEmpty ? nil : rawLabel, stripped)
        }

        return (nil, inlines)
    }

    private func stripLeadingCharacters(_ charCount: Int, from inlines: [Inline]) -> [Inline] {
        guard charCount > 0 else { return inlines }
        var remaining = charCount
        var result: [Inline] = []
        for inline in inlines {
            if remaining <= 0 {
                result.append(inline)
                continue
            }
            let len = inline.displayText.utf16.count
            if len <= remaining {
                remaining -= len
                continue
            }
            if case .text(let s, let style) = inline {
                let idx = s.utf16.index(s.startIndex, offsetBy: remaining)
                let tail = String(s[idx...]).trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty {
                    result.append(.text(tail, style: style))
                }
                remaining = 0
            } else {
                result.append(inline)
                remaining = 0
            }
        }
        return result
    }

    // MARK: - Footnote Definitions

    private func isFootnoteDefinitionElement(_ element: Element) -> Bool {
        let types = epubTypeAndRoleTokens(element)
        return types.contains("footnote") || types.contains("rearnote") || types.contains("endnote")
            || types.contains("doc-footnote") || types.contains("doc-rearnote") || types.contains("doc-endnote")
    }

    private func isFootnoteCollectionElement(_ element: Element) -> Bool {
        let types = epubTypeAndRoleTokens(element)
        return types.contains("footnotes") || types.contains("rearnotes") || types.contains("endnotes")
    }

    private func captureFootnoteDefinition(_ element: Element, id: String?) {
        let rawID = id ?? emptyToNil((try? element.attr("id")) ?? "")
        guard let rawID else { return }
        let key = "\(currentArchivePath)#\(rawID)"
        let inlines = parseFootnoteContentInlines(from: element)
        if !inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            footnoteDefinitions[key] = inlines
        }
    }

    private func captureFootnoteCollection(_ element: Element) {
        for child in element.children().array() {
            if let childID = emptyToNil((try? child.attr("id")) ?? "") {
                captureFootnoteDefinition(child, id: childID)
            } else {
                captureFootnoteCollection(child)
            }
        }
    }

    private func parseFootnoteContentInlines(from element: Element) -> [Inline] {
        var raw: [Inline] = []
        for child in element.getChildNodes() {
            if let el = child as? Element {
                if isSkippedElement(el) { continue }
                let types = epubTypeAndRoleTokens(el)
                if EPUBPackage.localTagName(el) == "a" && (types.contains("noteref") || types.contains("doc-noteref") || types.contains("backlink") || types.contains("doc-backlink")) {
                    continue
                }
                raw.append(contentsOf: parseInlineNode(el, style: []))
            } else {
                raw.append(contentsOf: parseInlineNode(child, style: []))
            }
        }
        var coalesced = coalesceInlines(raw)
        // Drop leading back-arrow or bracketed footnote marker if only punctuation/digits at start.
        if case .text(let first, let style)? = coalesced.first {
            let cleaned = first.replacingOccurrences(of: #"^(?:\[\d+\]|\d+[.)]?|↑|↩)\s*"#, with: "", options: .regularExpression)
            if cleaned.isEmpty {
                coalesced.removeFirst()
            } else {
                coalesced[0] = .text(cleaned, style: style)
            }
        }
        return coalesceInlines(coalesced)
    }

    // MARK: - Inline Parsing

    private func parseInlines(from element: Element, defaultStyle: InlineStyle = []) -> [Inline] {
        coalesceInlines(parseInlineNodes(element.getChildNodes(), style: defaultStyle))
    }

    private func parseInlines(from element: Element, collectedImages: inout [String]) -> [Inline] {
        var result: [Inline] = []
        for child in element.getChildNodes() {
            result.append(contentsOf: parseInlineNode(child, style: [], collectedImages: &collectedImages))
        }
        return coalesceInlines(result)
    }

    private func parseInlineNodes(_ nodes: [Node], style: InlineStyle) -> [Inline] {
        var result: [Inline] = []
        for node in nodes {
            result.append(contentsOf: parseInlineNode(node, style: style))
        }
        return coalesceInlines(result)
    }

    private func parseInlineNode(_ node: Node, style: InlineStyle) -> [Inline] {
        var unused: [String] = []
        return parseInlineNode(node, style: style, collectedImages: &unused, collectImages: false)
    }

    private func parseInlineNode(
        _ node: Node,
        style: InlineStyle,
        collectedImages: inout [String],
        collectImages: Bool = true
    ) -> [Inline] {
        if let textNode = node as? TextNode {
            let normalized = EPUBTextNormalizer.normalizeRawTextNode(textNode.getWholeText())
            return normalized.isEmpty ? [] : [.text(normalized, style: style)]
        }
        guard let el = node as? Element else { return [] }
        if isSkippedElement(el) { return [] }

        let tag = EPUBPackage.localTagName(el)

        if tag == "br" {
            return [.text("\n", style: style)]
        }
        if tag == "math" {
            let converted = MathMLConverter.convert(el)
            return [.math(latex: converted.latex, fallbackText: converted.fallbackText)]
        }
        if tag == "img" {
            if collectImages, let rel = materializeImage(fromImg: el), !collectedImages.contains(rel) {
                collectedImages.append(rel)
            }
            return []
        }
        if tag == "svg" {
            if collectImages, let rel = materializeSimpleSVGImage(el), !collectedImages.contains(rel) {
                collectedImages.append(rel)
            }
            return []
        }
        if tag == "a" {
            return handleAnchor(el, style: style, collectedImages: &collectedImages, collectImages: collectImages)
        }

        let updatedStyle = applyInlineStyle(tag: tag, element: el, base: style)
        var out: [Inline] = []
        for child in el.getChildNodes() {
            out.append(contentsOf: parseInlineNode(child, style: updatedStyle, collectedImages: &collectedImages, collectImages: collectImages))
        }
        return out
    }

    private func applyInlineStyle(tag: String, element: Element, base: InlineStyle) -> InlineStyle {
        var s = base
        switch tag {
        case "em", "i", "cite", "var", "dfn":
            s.insert(.italic)
        case "strong", "b":
            s.insert(.bold)
        case "code", "tt", "kbd", "samp":
            s.insert(.monospace)
        case "sup":
            s.insert(.superscript)
        case "sub":
            s.insert(.subscript_)
        default:
            break
        }
        return s
    }

    private func handleAnchor(
        _ a: Element,
        style: InlineStyle,
        collectedImages: inout [String],
        collectImages: Bool
    ) -> [Inline] {
        // Handle images nested inside <a> (e.g. clickable figure).
        if collectImages {
            for child in a.getChildNodes() {
                if let childEl = child as? Element {
                    let ctag = EPUBPackage.localTagName(childEl)
                    if ctag == "img", let rel = materializeImage(fromImg: childEl), !collectedImages.contains(rel) {
                        collectedImages.append(rel)
                    } else if ctag == "svg", let rel = materializeSimpleSVGImage(childEl), !collectedImages.contains(rel) {
                        collectedImages.append(rel)
                    }
                }
            }
        }

        let href = ((try? a.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = EPUBTextNormalizer.normalizeDisplayText(extractInlinePlainText(a))

        if text.isEmpty {
            // Empty anchor (<a id="..."/>) — register target only, emit nothing.
            if let id = emptyToNil((try? a.attr("id")) ?? "") ?? emptyToNil((try? a.attr("name")) ?? "") {
                pendingAnchorKeys.append("\(currentArchivePath)#\(id)")
            }
            return []
        }

        if href.isEmpty {
            return [.text(text, style: style)]
        }

        let lowerHref = href.lowercased()
        if lowerHref.hasPrefix("http://") || lowerHref.hasPrefix("https://") || lowerHref.hasPrefix("mailto:") {
            return [.link(text: text, url: href)]
        }

        let (targetPath, targetFragment) = EPUBPackage.resolveLinkTarget(href, relativeTo: currentArchivePath, zip: zip)
        let targetKey = targetFragment.map { "\(targetPath)#\($0)" } ?? targetPath

        if isFootnoteReference(a, href: href) {
            let mark = text
            let fnID = "pending:\(targetKey)"
            return [.footnoteRef(footnoteID: fnID, mark: mark)]
        }

        // Store raw archive targetKey temporarily; Pass 2 maps to Block.id if it targets heading/figure/table.
        return [.crossRef(display: text, targetBlockID: targetKey)]
    }

    private func isFootnoteReference(_ a: Element, href: String) -> Bool {
        let types = epubTypeAndRoleTokens(a)
        if types.contains("noteref") || types.contains("doc-noteref") {
            return true
        }
        let classes = classTokens(a)
        if classes.contains("noteref") || classes.contains("footnote-ref") || classes.contains("footnoteref") {
            return true
        }
        // Check if parent is <sup> and link text is a footnote marker like [1] or 1 or *
        if let parent = a.parent(), EPUBPackage.localTagName(parent) == "sup" {
            let txt = EPUBTextNormalizer.normalizeDisplayText((try? a.text()) ?? "")
            if txt.count <= 4 && !txt.isEmpty && href.contains("#") {
                return true
            }
        }
        return false
    }

    private func extractInlinePlainText(_ node: Node) -> String {
        if let tn = node as? TextNode {
            return EPUBTextNormalizer.normalizeRawTextNode(tn.getWholeText())
        }
        guard let el = node as? Element else { return "" }
        if isSkippedElement(el) { return "" }
        if EPUBPackage.localTagName(el) == "math" {
            return MathMLConverter.convert(el).fallbackText
        }
        return el.getChildNodes().map { extractInlinePlainText($0) }.joined()
    }

    // MARK: - Image Materialization

    private func materializeImage(fromImg imgEl: Element) -> String? {
        let src = ((try? imgEl.attr("src")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty else { return nil }
        // Skip explicit 1x1 tracking spacers
        if (try? imgEl.attr("width")) == "1" && (try? imgEl.attr("height")) == "1" {
            return nil
        }
        return materializeImagePath(src)
    }

    private func materializeSimpleSVGImage(_ svgEl: Element) -> String? {
        let descendants = (try? svgEl.getAllElements().array()) ?? []
        let complexTags: Set<String> = ["path", "circle", "ellipse", "polygon", "polyline", "line", "text"]
        if descendants.contains(where: { complexTags.contains(EPUBPackage.localTagName($0)) }) {
            return nil
        }
        guard let imgEl = descendants.first(where: { EPUBPackage.localTagName($0) == "image" }) else {
            return nil
        }
        let href = ((try? imgEl.attr("xlink:href")) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackHref = ((try? imgEl.attr("href")) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = href.isEmpty ? fallbackHref : href
        guard !resolved.isEmpty else { return nil }
        return materializeImagePath(resolved)
    }

    private func materializeImagePath(_ rawSrc: String) -> String? {
        if rawSrc.lowercased().hasPrefix("data:image/") {
            return materializeDataURIImage(rawSrc)
        }

        let archivePath = EPUBPackage.resolveManifestPath(rawSrc, relativeTo: currentArchivePath, in: zip)
        guard let entry = zip.entry(at: archivePath) else { return nil }

        // Avoid duplicating the book's cover image if encountered inside a cover page.
        if currentIsCoverPage, let coverArchivePath, entry.path == coverArchivePath {
            return nil
        }

        if let existing = imageArchiveToRelPath[entry.path] {
            return existing
        }

        guard let data = try? zip.readData(for: entry), !data.isEmpty else {
            return nil
        }

        do {
            let relPath = try writeImageData(data, suggestedName: (entry.path as NSString).lastPathComponent)
            imageArchiveToRelPath[entry.path] = relPath
            return relPath
        } catch {
            return nil
        }
    }

    private func materializeDataURIImage(_ dataURI: String) -> String? {
        guard let commaIdx = dataURI.firstIndex(of: ",") else { return nil }
        let header = String(dataURI[..<commaIdx]).lowercased()
        let payload = String(dataURI[dataURI.index(after: commaIdx)...])
        guard header.contains(";base64"),
              let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              !data.isEmpty else {
            return nil
        }
        let ext: String
        if header.contains("image/png") { ext = "png" }
        else if header.contains("image/webp") { ext = "webp" }
        else if header.contains("image/gif") { ext = "gif" }
        else { ext = "jpg" }
        return try? writeImageData(data, suggestedName: "embedded.\(ext)")
    }

    private func writeImageData(_ data: Data, suggestedName: String) throws -> String {
        let imgDir = assetsDir.appendingPathComponent("img", isDirectory: true)
        if !createdImgDir {
            try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)
            createdImgDir = true
        }

        let fileName = uniqueImageFilename(suggested: suggestedName)
        let destURL = imgDir.appendingPathComponent(fileName)
        try data.write(to: destURL, options: .atomic)
        return "img/\(fileName)"
    }

    private func uniqueImageFilename(suggested: String) -> String {
        let raw = suggested.isEmpty ? "image.png" : suggested
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        var safe = String(cleaned)
        if safe.isEmpty || safe.hasPrefix(".") {
            safe = "img_\(usedImageFilenames.count + 1)\(safe)"
        }

        if usedImageFilenames.insert(safe).inserted {
            return safe
        }
        let ext = (safe as NSString).pathExtension
        let stem = (safe as NSString).deletingPathExtension
        var counter = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)_\(counter)" : "\(stem)_\(counter).\(ext)"
            if usedImageFilenames.insert(candidate).inserted {
                return candidate
            }
            counter += 1
        }
    }

    // MARK: - Block Emission

    private func emitBlock(
        _ kind: BlockKind,
        role: BlockRole,
        sourceElement: Element?,
        isCrossRefTarget: Bool
    ) {
        if let pending = pendingTOCHeading {
            pendingTOCHeading = nil
            if case .heading = kind {
                // Current block is already a heading.
            } else {
                updateRoleForHeading(text: pending.title, rawLevel: pending.level)
                let tocBlockIdx = blocks.count
                let tocBlockID = "b\(tocBlockIdx)"
                blocks.append(Block(id: tocBlockID, kind: .heading(level: pending.level, number: nil, text: pending.title), role: currentRole))
                rawHeadingLevels[tocBlockIdx] = pending.level
                crossRefTargetBlockIDs.insert(tocBlockID)
                if fileFirstHeadingID[currentArchivePath] == nil {
                    fileFirstHeadingID[currentArchivePath] = tocBlockID
                }
                flushPendingAnchors(to: tocBlockID)
            }
        }

        let effectiveRole: BlockRole
        if case .heading = kind {
            effectiveRole = currentRole
        } else {
            effectiveRole = role == currentRole ? role : currentRole
        }

        let id = "b\(blocks.count)"
        blocks.append(Block(id: id, kind: kind, role: effectiveRole))
        if isCrossRefTarget {
            crossRefTargetBlockIDs.insert(id)
        }
        flushPendingAnchors(to: id)
        if let sourceElement {
            registerElementIDs(under: sourceElement, to: id)
        }
    }

    private func flushPendingAnchors(to blockID: String) {
        guard !pendingAnchorKeys.isEmpty else { return }
        for key in pendingAnchorKeys {
            if anchorToBlockID[key] == nil {
                anchorToBlockID[key] = blockID
            }
        }
        pendingAnchorKeys.removeAll(keepingCapacity: true)
    }

    private func registerElementIDs(under element: Element, to blockID: String) {
        if let elID = emptyToNil((try? element.attr("id")) ?? "") {
            anchorToBlockID["\(currentArchivePath)#\(elID)"] = blockID
        }
        if let descendants = try? element.select("[id]") {
            for desc in descendants.array() {
                if let dID = emptyToNil((try? desc.attr("id")) ?? "") {
                    let key = "\(currentArchivePath)#\(dID)"
                    if anchorToBlockID[key] == nil {
                        anchorToBlockID[key] = blockID
                    }
                }
            }
        }
    }

    // MARK: - Post-Pass Normalization & Resolution

    private func normalizeHeadingLevels() {
        let bodyLevels = rawHeadingLevels.compactMap { idx, lvl -> Int? in
            let role = blocks[idx].role
            return (role == .body || role == .references || role == .appendix) ? lvl : nil
        }
        let minLevel = bodyLevels.min() ?? rawHeadingLevels.values.min() ?? 1
        guard minLevel > 1 else { return }
        let shift = minLevel - 1

        for (idx, rawLevel) in rawHeadingLevels {
            if case .heading(_, let number, let text) = blocks[idx].kind {
                let adjusted = max(1, min(6, rawLevel - shift))
                blocks[idx].kind = .heading(level: adjusted, number: number, text: text)
            }
        }
    }

    private func resolveFootnotesAndCrossRefs() {
        for i in blocks.indices {
            switch blocks[i].kind {
            case .paragraph(let inlines):
                blocks[i].kind = .paragraph(resolveInlines(inlines))
            case .list(let ordered, let items):
                blocks[i].kind = .list(ordered: ordered, items: items.map { resolveInlines($0) })
            case .table(var table):
                table.caption = resolveInlines(table.caption)
                table.notes = table.notes.map { resolveInlines($0) }
                table.rows = table.rows.map { row in
                    row.map { cell in
                        var updated = cell
                        updated.content = resolveInlines(cell.content)
                        return updated
                    }
                }
                blocks[i].kind = .table(table)
            case .figure(var figure):
                figure.caption = resolveInlines(figure.caption)
                blocks[i].kind = .figure(figure)
            case .code(let caption, let text):
                blocks[i].kind = .code(caption: caption.map { resolveInlines($0) }, text: text)
            case .reference(let label, let content):
                blocks[i].kind = .reference(label: label, content: resolveInlines(content))
            case .heading, .equation:
                break
            }
        }

        // Resolve cross-refs inside footnote contents as well.
        for i in resolvedFootnotes.indices {
            resolvedFootnotes[i].content = resolveInlines(resolvedFootnotes[i].content, allowFootnoteRefs: false)
        }
    }

    private func resolveInlines(_ inlines: [Inline], allowFootnoteRefs: Bool = true) -> [Inline] {
        var out: [Inline] = []
        out.reserveCapacity(inlines.count)

        for inline in inlines {
            switch inline {
            case .footnoteRef(let rawID, let mark):
                guard allowFootnoteRefs, rawID.hasPrefix("pending:") else {
                    out.append(inline)
                    continue
                }
                let targetKey = String(rawID.dropFirst("pending:".count))
                if let defInlines = footnoteDefinitions[targetKey] {
                    let fnID: String
                    if let existing = footnoteKeyToID[targetKey] {
                        fnID = existing
                    } else {
                        fnID = "fn\(resolvedFootnotes.count + 1)"
                        footnoteKeyToID[targetKey] = fnID
                        resolvedFootnotes.append(Footnote(id: fnID, mark: mark, content: defInlines))
                    }
                    out.append(.footnoteRef(footnoteID: fnID, mark: mark))
                } else if let blockID = resolveCrossRefTargetBlockID(targetKey) {
                    out.append(.crossRef(display: mark, targetBlockID: blockID))
                } else {
                    out.append(.text(mark, style: .superscript))
                }

            case .crossRef(let display, let rawTarget):
                guard let rawTarget, !rawTarget.isEmpty else {
                    out.append(.text(display, style: []))
                    continue
                }
                // If link points to a footnote definition even without epub:type="noteref", promote it to footnoteRef!
                if allowFootnoteRefs, let defInlines = footnoteDefinitions[rawTarget] {
                    let fnID: String
                    if let existing = footnoteKeyToID[rawTarget] {
                        fnID = existing
                    } else {
                        fnID = "fn\(resolvedFootnotes.count + 1)"
                        footnoteKeyToID[rawTarget] = fnID
                        resolvedFootnotes.append(Footnote(id: fnID, mark: display, content: defInlines))
                    }
                    out.append(.footnoteRef(footnoteID: fnID, mark: display))
                } else if let resolvedBlockID = resolveCrossRefTargetBlockID(rawTarget) {
                    out.append(.crossRef(display: display, targetBlockID: resolvedBlockID))
                } else {
                    out.append(.text(display, style: []))
                }

            default:
                out.append(inline)
            }
        }

        return coalesceInlines(out)
    }

    private func resolveCrossRefTargetBlockID(_ targetKey: String) -> String? {
        if let mapped = anchorToBlockID[targetKey], crossRefTargetBlockIDs.contains(mapped) {
            return mapped
        }
        if !targetKey.contains("#"), let firstHeading = fileFirstHeadingID[targetKey] {
            return firstHeading
        }
        return nil
    }

    // MARK: - Element Classification Helpers

    private func isBlockLikeElement(_ element: Element) -> Bool {
        let tag = EPUBPackage.localTagName(element)
        if Self.blockTagNames.contains(tag) {
            return true
        }
        if tag == "math" {
            let display = ((try? element.attr("display")) ?? "").lowercased()
            return display == "block"
        }
        return false
    }

    private func isSkippedElement(_ element: Element) -> Bool {
        let tag = EPUBPackage.localTagName(element)
        if Self.skippedTags.contains(tag) { return true }

        if element.hasAttr("hidden") { return true }

        if let style = try? element.attr("style"), !style.isEmpty {
            let compact = style.lowercased().filter { !$0.isWhitespace }
            if compact.contains("display:none") || compact.contains("visibility:hidden") {
                return true
            }
        }

        let types = epubTypeAndRoleTokens(element)
        if !types.isDisjoint(with: Self.skippedEpubTypesOrRoles) {
            return true
        }

        let classes = classTokens(element)
        if !classes.isDisjoint(with: Self.skippedClassTokens) {
            return true
        }

        // Drop page-number spans/anchors like <span id="page_12">12</span>
        if tag == "span" || tag == "a" {
            if let id = emptyToNil((try? element.attr("id")) ?? "")?.lowercased(),
               (id.hasPrefix("page") || id.hasPrefix("pg")) {
                let text = EPUBTextNormalizer.normalizeDisplayText((try? element.text()) ?? "")
                if text.count <= 6 && text.allSatisfy({ $0.isNumber || "ivxlcdmIVXLCDM[]().".contains($0) }) {
                    // Register anchor before skipping if empty or page marker
                    return true
                }
            }
        }

        return false
    }

    private func epubTypeAndRoleTokens(_ element: Element) -> Set<String> {
        var tokens: Set<String> = []
        if let epubType = EPUBPackage.attrCaseInsensitive(element, localName: "type"), !epubType.isEmpty {
            for t in epubType.split(whereSeparator: \.isWhitespace) {
                tokens.insert(t.lowercased())
            }
        }
        if let role = try? element.attr("role"), !role.isEmpty {
            for t in role.split(whereSeparator: \.isWhitespace) {
                tokens.insert(t.lowercased())
            }
        }
        return tokens
    }

    private func classTokens(_ element: Element) -> Set<String> {
        guard let cls = try? element.attr("class"), !cls.isEmpty else { return [] }
        return Set(cls.split(whereSeparator: \.isWhitespace).map { $0.lowercased() })
    }

    private func textIgnoringMediaAndMath(_ element: Element) -> String {
        var out = ""
        for child in element.getChildNodes() {
            if let tn = child as? TextNode {
                out += EPUBTextNormalizer.normalizeRawTextNode(tn.getWholeText())
            } else if let el = child as? Element {
                if isSkippedElement(el) { continue }
                let tag = EPUBPackage.localTagName(el)
                if tag == "img" || tag == "svg" || tag == "math" { continue }
                out += textIgnoringMediaAndMath(el)
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractSingleParagraphMedia(in element: Element) -> [String]? {
        var paths: [String] = []
        var stack: [Element] = element.children().array().reversed()
        while let el = stack.popLast() {
            if isSkippedElement(el) { continue }
            let tag = EPUBPackage.localTagName(el)
            if tag == "img" {
                if let rel = materializeImage(fromImg: el) {
                    paths.append(rel)
                }
            } else if tag == "svg" {
                if let rel = materializeSimpleSVGImage(el) {
                    paths.append(rel)
                }
            } else {
                for c in el.children().array().reversed() {
                    stack.append(c)
                }
            }
        }
        return paths.isEmpty ? nil : paths
    }

    private func emptyToNil(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func coalesceInlines(_ input: [Inline]) -> [Inline] {
        var result: [Inline] = []
        for item in input {
            switch item {
            case .text(var str, let style):
                guard !str.isEmpty else { continue }
                if let prev = result.last {
                    if prev.displayText.hasSuffix(" ") && str.hasPrefix(" ") {
                        str = String(str.dropFirst())
                    }
                }
                guard !str.isEmpty else { continue }
                if case .text(let prevStr, let prevStyle)? = result.last, prevStyle == style {
                    result[result.count - 1] = .text(prevStr + str, style: style)
                } else {
                    result.append(.text(str, style: style))
                }
            default:
                result.append(item)
            }
        }

        if case .text(let firstStr, let firstStyle)? = result.first {
            let trimmed = firstStr.trimmingLeadingSpaces()
            if trimmed.isEmpty {
                result.removeFirst()
            } else {
                result[0] = .text(trimmed, style: firstStyle)
            }
        }
        if case .text(let lastStr, let lastStyle)? = result.last {
            let trimmed = lastStr.trimmingTrailingSpaces()
            if trimmed.isEmpty {
                result.removeLast()
            } else {
                result[result.count - 1] = .text(trimmed, style: lastStyle)
            }
        }

        return result
    }
}

private extension String {
    func trimmingLeadingSpaces() -> String {
        var idx = startIndex
        while idx < endIndex && self[idx] == " " {
            idx = index(after: idx)
        }
        return idx == startIndex ? self : String(self[idx...])
    }

    func trimmingTrailingSpaces() -> String {
        var idx = endIndex
        while idx > startIndex {
            let prev = index(before: idx)
            if self[prev] == " " {
                idx = prev
            } else {
                break
            }
        }
        return idx == endIndex ? self : String(self[..<idx])
    }
}
