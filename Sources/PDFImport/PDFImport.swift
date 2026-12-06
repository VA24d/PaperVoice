import CoreGraphics
import Foundation
import PDFKit
import PaperModel

/// On-device PDF importer using PDFKit, CoreGraphics content scanning, and Vision document layout recognition.
public struct PDFImporter: PaperImporter {
    public init() {}

    public func importPaper(pdfURL: URL, assetsDir: URL) async throws -> Paper {
        guard let document = PDFDocument(url: pdfURL), document.pageCount > 0 else {
            throw ImportError.unreadablePDF
        }

        // 1. Extract text lines, fonts, XObjects, vector regions, and rules per page
        let (rawPages, bodyFontSize) = TextExtractor.extractDocument(document)

        // 2. Filter page furniture (headers, footers, page numbers, rotated stamps, margin line numbers)
        let (cleanPages, stampArxivID) = FurnitureFilter.filter(pages: rawPages)

        let arxivID = stampArxivID
            ?? detectArxivID(in: document, pdfURL: pdfURL)

        let metadataTitle = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let fallbackTitle = metadataTitle ?? pdfURL.deletingPathExtension().lastPathComponent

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
        return BlockBuilder.buildPaper(
            pages: processedPages,
            footnotes: allFootnotes,
            bodyFontSize: bodyFontSize,
            arxivID: arxivID,
            pdfMetadataTitle: metadataTitle,
            fallbackTitle: fallbackTitle
        )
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
