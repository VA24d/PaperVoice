import CoreGraphics
import Foundation
import PDFKit
import PaperModel

/// On-device PDF importer using PDFKit, CoreGraphics content scanning, and Vision document layout recognition.
public struct PDFImporter: PaperImporter {
    public init() {}

    public func importPaper(pdfURL: URL, assetsDir: URL) async throws -> Paper {
        try await importPaper(pdfURL: pdfURL, assetsDir: assetsDir, originalFileName: nil)
    }

    /// `originalFileName` is the name the user imported. The app copies every PDF to `original.pdf`
    /// first, so without it a PDF with no usable title would be called "original".
    public func importPaper(pdfURL: URL, assetsDir: URL, originalFileName: String?) async throws -> Paper {
        guard let document = PDFDocument(url: pdfURL), document.pageCount > 0 else {
            throw ImportError.unreadablePDF
        }

        // 1. Extract text lines, fonts, XObjects, vector regions, and rules per page
        let (rawPages, bodyFontSize) = TextExtractor.extractDocument(document)

        // 2. Filter page furniture (headers, footers, page numbers, rotated stamps, margin line numbers)
        let (cleanPages, stampArxivID) = FurnitureFilter.filter(pages: rawPages)

        let arxivID = stampArxivID
            ?? detectArxivID(in: document, pdfURL: pdfURL)

        let metadataTitle = PDFTitleCleanup.usableMetadataTitle(
            document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)
        let fallbackTitle = metadataTitle
            ?? PDFTitleCleanup.titleFromFileName(originalFileName.map { URL(fileURLWithPath: $0) } ?? pdfURL)

        // 3. Per-page structural detection (tables, figures, equations, footnotes) + column ordering
        var processedPages: [PageProcessedElements] = []
        var allFootnotes: [Footnote] = []
        var tableCounter = 0
        var figureCounter = 0
        var equationCounter = 0
        var footnoteCounter = 0

        for extractedPage in cleanPages {
            guard let pdfPage = document.page(at: extractedPage.pageIndex) else { continue }
            let layout = ColumnOrdering.detectLayout(lines: extractedPage.lines, pageBounds: extractedPage.pageBounds)

            // Figures first (or XObject bounds) help filter Vision table false positives inside diagrams
            let figureCandidates = FigureExtractor.extractFigures(
                page: pdfPage,
                extractedPage: extractedPage,
                bodyFontSize: bodyFontSize,
                tableBounds: [],
                tableConsumedLineIDs: [],
                assetsDir: assetsDir,
                figureCounter: &figureCounter
            )

            // Tables via Vision RecognizeDocumentsRequest (iOS 26 / macOS 26+)
            let tables = await TableExtractor.extractTables(
                page: pdfPage,
                extractedPage: extractedPage,
                layout: layout,
                figureBounds: figureCandidates.map(\.bounds),
                assetsDir: assetsDir,
                tableCounter: &tableCounter
            )

            // Keep figures that don't collide with confirmed tables
            let tableBoundsList = tables.map(\.bounds)
            let figures = figureCandidates.filter { fig in
                !tableBoundsList.contains { tb in
                    let inter = tb.intersection(fig.bounds)
                    return !inter.isNull && (inter.width * inter.height) > (fig.bounds.width * fig.bounds.height) * 0.5
                }
            }

            var consumedLineIDs = Set<Int>()
            for t in tables { consumedLineIDs.formUnion(t.consumedLineIDs) }
            for f in figures { consumedLineIDs.formUnion(f.consumedLineIDs) }

            // Display equations
            let equations = EquationDetector.detectDisplayEquations(
                page: pdfPage,
                extractedPage: extractedPage,
                layout: layout,
                bodyFontSize: bodyFontSize,
                excludedLineIDs: consumedLineIDs,
                assetsDir: assetsDir,
                equationCounter: &equationCounter
            )
            for eq in equations { consumedLineIDs.formUnion(eq.consumedLineIDs) }

            // Footnotes at bottom of page/column
            let fnResult = FootnoteExtractor.extractFootnotes(
                extractedPage: extractedPage,
                layout: layout,
                bodyFontSize: bodyFontSize,
                excludedLineIDs: consumedLineIDs,
                footnoteCounter: &footnoteCounter
            )
            allFootnotes.append(contentsOf: fnResult.footnotes)
            consumedLineIDs.formUnion(fnResult.consumedLineIDs)

            // Assemble remaining lines + structural elements and sort in reading order
            var elements: [PageElement] = []
            for line in extractedPage.lines where !consumedLineIDs.contains(line.id) && !line.insideGraphic {
                elements.append(PageElement(bounds: line.bounds, kind: .line(line)))
            }
            for eq in equations {
                elements.append(PageElement(bounds: eq.bounds, kind: .equation(eq)))
            }
            for tbl in tables {
                let isWide = tbl.fullBoundsWithCaption.width > extractedPage.pageBounds.width * 0.52
                elements.append(PageElement(bounds: tbl.fullBoundsWithCaption, kind: .table(tbl), forceFullWidth: isWide))
            }
            for fig in figures {
                let isWide = fig.fullBoundsWithCaption.width > extractedPage.pageBounds.width * 0.52
                elements.append(PageElement(bounds: fig.fullBoundsWithCaption, kind: .figure(fig), forceFullWidth: isWide))
            }

            let ordered = ColumnOrdering.orderElements(
                elements,
                layout: layout,
                pageIndex: extractedPage.pageIndex,
                pageBounds: extractedPage.pageBounds
            )

            processedPages.append(PageProcessedElements(
                pageIndex: extractedPage.pageIndex,
                pageBounds: extractedPage.pageBounds,
                layout: layout,
                orderedElements: ordered,
                footnoteMarks: fnResult.markToID
            ))
        }

        // 4. Build Paper blocks, roles, paragraphs, citations, and cross-references
        var paper = BlockBuilder.buildPaper(
            pages: processedPages,
            footnotes: allFootnotes,
            bodyFontSize: bodyFontSize,
            arxivID: arxivID,
            pdfMetadataTitle: metadataTitle,
            fallbackTitle: fallbackTitle
        )
        let attributes = document.documentAttributes
        paper.documentDate = PaperDate.best(
            arxivID: paper.arxivID,
            pdfCreation: attributes?[PDFDocumentAttribute.creationDateAttribute] as? Date,
            pdfModification: attributes?[PDFDocumentAttribute.modificationDateAttribute] as? Date)
        return paper
    }

    private func detectArxivID(in document: PDFDocument, pdfURL: URL) -> String? {
        if let p0Text = document.page(at: 0)?.string,
           let id = FurnitureFilter.parseArxivStamp(p0Text) {
            return id
        }
        let filename = pdfURL.lastPathComponent
        if let regex = try? NSRegularExpression(pattern: #"(?<!\d)(\d{4}\.\d{4,5})(?:v\d+)?(?!\d)"#),
           let m = regex.firstMatch(in: filename, range: NSRange(location: 0, length: (filename as NSString).length)) {
            return (filename as NSString).substring(with: m.range(at: 1))
        }
        return nil
    }
}

/// PDF producers often leave junk in the Title field ("original", "Microsoft Word - draft.docx", "untitled").
enum PDFTitleCleanup {
    private static let junkTitles: Set<String> = [
        "original", "untitled", "title", "document", "book", "pdf", "none", "null", "unknown", "draft", "main", "paper",
    ]

    static func usableMetadataTitle(_ raw: String?) -> String? {
        guard var title = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        if let r = title.range(of: #"^Microsoft (?:Word|PowerPoint) - "#, options: .regularExpression) {
            title.removeSubrange(r)
        }
        let lower = title.lowercased()
        if junkTitles.contains(lower) { return nil }
        // File names and paths ("draft_v3.docx", "C:\\books\\x.pdf"), bare numbers and IDs.
        if lower.range(of: #"\.(?:pdf|docx?|tex|dvi|ps|indd|qxd|rtf|txt)$"#, options: .regularExpression) != nil { return nil }
        if title.contains("\\") || title.hasPrefix("/") { return nil }
        if title.range(of: #"^[\d\W_]+$"#, options: .regularExpression) != nil { return nil }
        if title.count < 4 || !title.contains(where: \.isLetter) { return nil }
        return title
    }

    /// The file name without its extension and the import queue's "<UUID>-" prefix.
    static func titleFromFileName(_ url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if let r = name.range(of: #"^[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}-"#, options: .regularExpression) {
            name.removeSubrange(r)
        }
        name = name.replacingOccurrences(of: #"\(\d+\)$"#, with: "", options: .regularExpression)
        return name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }
}
