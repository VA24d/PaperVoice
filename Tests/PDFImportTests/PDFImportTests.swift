import CoreGraphics
import Foundation
import PDFKit
import PaperModel
import Testing
@testable import PDFImport

private let samplePapersRoot = "/Users/va/Downloads/david_lo_top10_papers"
private let r2vulRelativePath = "03_MultiAgent_and_RL_Security/10_R2Vul_RLAIF_Distillation_2504.04699.pdf"

private func makeLine(
    id: Int,
    pageIndex: Int = 0,
    text: String,
    bounds: CGRect,
    fontSize: CGFloat = 10,
    fontName: String = "NimbusRomNo9L-Regu",
    isBold: Bool = false,
    isItalic: Bool = false,
    isMathFont: Bool = false,
    isRotated: Bool = false
) -> ExtractedLine {
    let span = ExtractedSpan(
        text: text,
        bounds: bounds,
        fontSize: fontSize,
        fontName: fontName,
        isBold: isBold,
        isItalic: isItalic,
        isMonospace: false,
        isMathFont: isMathFont,
        isSuperscript: false,
        isSubscript: false
    )
    return ExtractedLine(
        id: id,
        pageIndex: pageIndex,
        text: text,
        spans: [span],
        bounds: bounds,
        fontSize: fontSize,
        fontName: fontName,
        isBold: isBold,
        isRotated: isRotated,
        insideGraphic: false
    )
}

@Suite("PDFImport Unit Tests")
struct PDFImportUnitTests {
    @Test("Unreadable PDF throws ImportError.unreadablePDF")
    func unreadablePDFThrows() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let badPDF = tmp.appendingPathComponent("missing.pdf")
        let importer = PDFImporter()
        await #expect(throws: ImportError.unreadablePDF) {
            _ = try await importer.importPaper(pdfURL: badPDF, assetsDir: tmp)
        }
    }

    @Test("FurnitureFilter strips repeating headers, lone page numbers, arXiv stamps, and margin line numbers")
    func furnitureRemoval() {
        let pageSize = CGRect(x: 0, y: 0, width: 612, height: 792)
        var pages: [ExtractedPage] = []

        for p in 0..<5 {
            var lines: [ExtractedLine] = [
                makeLine(id: 0, pageIndex: p, text: "Running Title Header \(p + 1)", bounds: CGRect(x: 150, y: 745, width: 200, height: 10)),
                makeLine(id: 1, pageIndex: p, text: "\(p + 1)", bounds: CGRect(x: 300, y: 35, width: 12, height: 10)),
                makeLine(id: 2, pageIndex: p, text: "Body paragraph line on page \(p).", bounds: CGRect(x: 60, y: 500, width: 220, height: 10)),
            ]
            if p == 0 {
                lines.append(makeLine(
                    id: 3, pageIndex: 0,
                    text: "arXiv:2504.04699v2 [cs.SE] 7 Aug 2025",
                    bounds: CGRect(x: 17, y: 220, width: 20, height: 340),
                    isRotated: true
                ))
                // Margin line numbers 1..6
                for ln in 1...6 {
                    lines.append(makeLine(
                        id: 10 + ln, pageIndex: 0,
                        text: String(format: "%03d", ln),
                        bounds: CGRect(x: 24, y: CGFloat(600 - ln * 20), width: 16, height: 9)
                    ))
                }
            }
            pages.append(ExtractedPage(
                pageIndex: p, pageBounds: pageSize, lines: lines,
                textOps: [], xobjects: [], vectorClusters: [], horizontalRules: []
            ))
        }

        let (filtered, arxivID) = FurnitureFilter.filter(pages: pages)
        #expect(arxivID == "2504.04699")
        for page in filtered {
            let texts = page.lines.map(\.text)
            #expect(texts.count == 1)
            #expect(texts.first?.hasPrefix("Body paragraph") == true)
        }
    }

    @Test("ColumnOrdering orders full-width spans with left column then right column between them")
    func twoColumnOrdering() {
        let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        var lines: [ExtractedLine] = []
        var elements: [PageElement] = []

        // Top full-width span
        let fwTop = makeLine(id: 0, text: "Full width banner", bounds: CGRect(x: 60, y: 700, width: 490, height: 14))
        lines.append(fwTop)
        elements.append(PageElement(bounds: fwTop.bounds, kind: .line(fwTop)))

        // Left & right columns below banner
        for i in 0..<4 {
            let y = CGFloat(600 - i * 20)
            let l = makeLine(id: 10 + i, text: "L\(i)", bounds: CGRect(x: 54, y: y, width: 230, height: 10))
            let r = makeLine(id: 20 + i, text: "R\(i)", bounds: CGRect(x: 319, y: y, width: 230, height: 10))
            lines.append(contentsOf: [l, r])
            elements.append(PageElement(bounds: l.bounds, kind: .line(l)))
            elements.append(PageElement(bounds: r.bounds, kind: .line(r)))
        }

        let layout = ColumnOrdering.detectLayout(lines: lines, pageBounds: pageBounds)
        if case .singleColumn = layout {
            Issue.record("Expected two-column layout")
        }

        let ordered = ColumnOrdering.orderElements(elements, layout: layout, pageIndex: 1, pageBounds: pageBounds)
        let texts = ordered.compactMap { el -> String? in
            if case .line(let l) = el.kind { return l.text }
            return nil
        }
        #expect(texts == ["Full width banner", "L0", "L1", "L2", "L3", "R0", "R1", "R2", "R3"])
    }

    @Test("InlineBuilder parses citations, cross-refs, inline math, and footnote refs")
    func inlineParsing() {
        let spans = [
            ExtractedSpan(
                text: "We use ORPO (Hong, Lee, and Thorne 2024) and prior work [12], [3, 5] plus Smith et al. (2021) with ",
                bounds: CGRect(x: 54, y: 400, width: 200, height: 10),
                fontSize: 10, fontName: "NimbusRomNo9L-Regu",
                isBold: false, isItalic: false, isMonospace: false, isMathFont: false,
                isSuperscript: false, isSubscript: false
            ),
            ExtractedSpan(
                text: "L",
                bounds: CGRect(x: 254, y: 400, width: 7, height: 10),
                fontSize: 10, fontName: "CMSY10",
                isBold: false, isItalic: false, isMonospace: false, isMathFont: true,
                isSuperscript: false, isSubscript: false
            ),
            ExtractedSpan(
                text: "OR",
                bounds: CGRect(x: 261, y: 398, width: 10, height: 7),
                fontSize: 7, fontName: "CMR7",
                isBold: false, isItalic: false, isMonospace: false, isMathFont: false,
                isSuperscript: false, isSubscript: true
            ),
            ExtractedSpan(
                text: " in Figure 1",
                bounds: CGRect(x: 271, y: 400, width: 50, height: 10),
                fontSize: 10, fontName: "NimbusRomNo9L-Regu",
                isBold: false, isItalic: false, isMonospace: false, isMathFont: false,
                isSuperscript: false, isSubscript: false
            ),
            ExtractedSpan(
                text: "2",
                bounds: CGRect(x: 321, y: 404, width: 5, height: 7),
                fontSize: 7, fontName: "CMR7",
                isBold: false, isItalic: false, isMonospace: false, isMathFont: false,
                isSuperscript: true, isSubscript: false
            ),
        ]
        let line = ExtractedLine(
            id: 0, pageIndex: 0, text: spans.map(\.text).joined(),
            spans: spans, bounds: CGRect(x: 54, y: 398, width: 272, height: 13),
            fontSize: 10, fontName: "NimbusRomNo9L-Regu", isBold: false, isRotated: false, insideGraphic: false
        )

        let inlines = InlineBuilder.buildInlines(from: [line], footnoteMarks: ["2": "fn2"])
        let citations = inlines.compactMap { if case .citation(let d, _) = $0 { return d }; return nil }
        let maths = inlines.compactMap { if case .math(_, let f) = $0 { return f }; return nil }
        let refs = inlines.compactMap { if case .crossRef(let d, _) = $0 { return d }; return nil }
        let fns = inlines.compactMap { if case .footnoteRef(let id, let m) = $0 { return "\(id):\(m)" }; return nil }

        #expect(citations.contains("(Hong, Lee, and Thorne 2024)"))
        #expect(citations.contains("[12]"))
        #expect(citations.contains("[3, 5]"))
        #expect(citations.contains("Smith et al. (2021)"))
        #expect(maths == ["LOR"])
        #expect(refs == ["Figure 1"])
        #expect(fns == ["fn2:2"])
    }

    @Test("BlockBuilder de-hyphenates broken words and preserves compound hyphens")
    func dehyphenationAndHeadings() {
        let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let l0 = makeLine(id: 0, text: "3.2 Reasoning Distillation with RLAIF", bounds: CGRect(x: 54, y: 600, width: 200, height: 12), fontSize: 11, isBold: true)
        let l1 = makeLine(id: 1, text: "We detect vulner-", bounds: CGRect(x: 54, y: 580, width: 220, height: 10))
        let l2 = makeLine(id: 2, text: "ability patterns using cross-", bounds: CGRect(x: 54, y: 568, width: 220, height: 10))
        let l3 = makeLine(id: 3, text: "lingual fine-tuning.", bounds: CGRect(x: 54, y: 556, width: 150, height: 10))

        let page = PageProcessedElements(
            pageIndex: 0,
            pageBounds: pageBounds,
            layout: .singleColumn,
            orderedElements: [l0, l1, l2, l3].map { PageElement(bounds: $0.bounds, kind: .line($0)) },
            footnoteMarks: [:]
        )

        let paper = BlockBuilder.buildPaper(pages: [page], footnotes: [], bodyFontSize: 10, arxivID: nil, fallbackTitle: "Test")
        #expect(paper.blocks.count == 2)
        if case .heading(let level, let number, let text) = paper.blocks[0].kind {
            #expect(level == 2)
            #expect(number == "3.2")
            #expect(text == "Reasoning Distillation with RLAIF")
        } else {
            Issue.record("Expected heading block at index 0")
        }
        if case .paragraph(let inlines) = paper.blocks[1].kind {
            let joined = inlines.displayText
            #expect(joined.contains("vulnerability"))
            #expect(joined.contains("cross-lingual"))
        } else {
            Issue.record("Expected paragraph block at index 1")
        }
    }
}

@Suite("PDFImport Sample Paper Golden Tests")
struct PDFImportGoldenTests {
    @Test(
        "R2Vul paper golden structure, equations, table, figure, order, and roles",
        .enabled(if: FileManager.default.fileExists(atPath: "\(samplePapersRoot)/\(r2vulRelativePath)"))
    )
    func r2vulGolden() async throws {
        let pdfURL = URL(fileURLWithPath: "\(samplePapersRoot)/\(r2vulRelativePath)")
        let assetsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFImportGolden-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: assetsDir) }

        let paper = try await PDFImporter().importPaper(pdfURL: pdfURL, assetsDir: assetsDir)

        #expect(paper.source == .pdfOnDevice)
        #expect(paper.arxivID == "2504.04699")
        #expect(paper.title.contains("Reasoning"))
        #expect(paper.authors.count >= 10)
        #expect(paper.authors.contains("Martin Weyssow"))
        #expect(paper.authors.contains("David Lo"))

        // Sequential block IDs b0..b(n-1) and pageIndex set
        for (idx, block) in paper.blocks.enumerated() {
            #expect(block.id == "b\(idx)")
            #expect(block.pageIndex != nil)
        }

        // No arXiv stamp or lone page number paragraphs
        for block in paper.blocks {
            let text = blockText(block)
            #expect(!text.contains("arXiv:2504"))
            if case .paragraph(let inlines) = block.kind {
                let t = inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                #expect(t.range(of: #"^\d{1,3}$"#, options: .regularExpression) == nil, "Stray page number paragraph: \(t)")
            }
        }

        // Roles present
        let roles = Set(paper.blocks.map(\.role))
        #expect(roles.contains(.abstract))
        #expect(roles.contains(.body))
        #expect(roles.contains(.references))
        #expect(roles.contains(.appendix))

        let refBlocks = paper.blocks.filter {
            if case .reference = $0.kind { return true }
            return false
        }
        #expect(refBlocks.count >= 20)

        // Heading "3.2 Reasoning Distillation with RLAIF" level 2
        let hasHeading32 = paper.blocks.contains { block in
            if case .heading(let level, let number, let text) = block.kind {
                return level == 2 && number == "3.2" && text == "Reasoning Distillation with RLAIF"
            }
            return false
        }
        #expect(hasHeading32)

        // Equations (1), (2), (3) on pageIndex 2 with existing PNG images
        let page2Eqs = paper.blocks.compactMap { block -> Equation? in
            guard block.pageIndex == 2, case .equation(let eq) = block.kind else { return nil }
            return eq
        }
        let eqNumbers = Set(page2Eqs.compactMap(\.number))
        #expect(eqNumbers.contains("(1)"))
        #expect(eqNumbers.contains("(2)"))
        #expect(eqNumbers.contains("(3)"))
        for eq in page2Eqs {
            if let img = eq.imagePath {
                #expect(FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent(img).path))
            } else {
                Issue.record("Expected cropped imagePath for equation \(eq.number ?? "")")
            }
        }

        // Table 1 present with cells & caption
        let table1 = paper.blocks.compactMap { block -> Table? in
            guard case .table(let t) = block.kind else { return nil }
            return t.caption.displayText.hasPrefix("Table 1") ? t : nil
        }.first
        #expect(table1 != nil)
        #expect((table1?.rows.count ?? 0) >= 10)
        #expect((table1?.headerRowCount ?? 0) >= 1)

        // Figure 1 present with cropped image
        let fig1 = paper.blocks.compactMap { block -> Figure? in
            guard case .figure(let f) = block.kind else { return nil }
            return f.caption.displayText.hasPrefix("Figure 1") ? f : nil
        }.first
        #expect(fig1 != nil)
        #expect(fig1?.imagePaths.isEmpty == false)
        if let firstImg = fig1?.imagePaths.first {
            #expect(FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent(firstImg).path))
        }

        // Two-column reading order on pageIndex 2: "truly vulnerable" before "Figure 1 shows excerpts"
        let page2Paragraphs = paper.blocks.compactMap { block -> String? in
            guard block.pageIndex == 2, case .paragraph(let inlines) = block.kind else { return nil }
            return inlines.displayText
        }
        let idxTruly = page2Paragraphs.firstIndex { $0.hasPrefix("truly vulnerable") }
        let idxFigShows = page2Paragraphs.firstIndex { $0.contains("Figure 1 shows excerpts") }
        #expect(idxTruly != nil)
        #expect(idxFigShows != nil)
        if let a = idxTruly, let b = idxFigShows {
            #expect(a <= b)
        }

        // Footnotes extracted
        #expect(!paper.footnotes.isEmpty)
    }

    @Test(
        "Furniture removal and import smoke test across all 10 sample PDFs",
        .enabled(if: FileManager.default.fileExists(atPath: samplePapersRoot))
    )
    func furnitureAcrossAllSamplePDFs() async throws {
        let rootURL = URL(fileURLWithPath: samplePapersRoot)
        let pdfURLs = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

        #expect(pdfURLs.count == 10)
        let importer = PDFImporter()

        for pdfURL in pdfURLs {
            let assetsDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("PDFImportAll-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: assetsDir) }

            let paper = try await importer.importPaper(pdfURL: pdfURL, assetsDir: assetsDir)
            #expect(!paper.title.isEmpty, "Empty title for \(pdfURL.lastPathComponent)")
            #expect(!paper.blocks.isEmpty, "Empty blocks for \(pdfURL.lastPathComponent)")
            #expect(paper.arxivID != nil, "Missing arxivID for \(pdfURL.lastPathComponent)")

            for block in paper.blocks {
                let text = blockText(block)
                if let aid = paper.arxivID {
                    #expect(!text.contains("arXiv:\(aid)"), "Stray arXiv stamp in \(pdfURL.lastPathComponent): \(text.prefix(80))")
                }
                #expect(!text.contains("[cs.SE]"), "Stray arXiv category stamp in \(pdfURL.lastPathComponent): \(text.prefix(80))")
                #expect(!text.contains("JOURNAL OF LATEX CLASS FILES"), "Stray running header in \(pdfURL.lastPathComponent)")
                #expect(!text.contains("Publication date:"), "Stray ACM footer in \(pdfURL.lastPathComponent)")
                #expect(!text.contains("IEEE Security & Privacy Magazine"), "Stray IEEE footer in \(pdfURL.lastPathComponent)")
                if case .paragraph(let inlines) = block.kind {
                    let t = inlines.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                    #expect(t.range(of: #"^\d{1,3}$"#, options: .regularExpression) == nil,
                            "Stray page number paragraph in \(pdfURL.lastPathComponent): \(t)")
                }
            }
        }
    }

    private func blockText(_ block: Block) -> String {
        switch block.kind {
        case .heading(_, let num, let text): return [num, text].compactMap { $0 }.joined(separator: " ")
        case .paragraph(let i): return i.displayText
        case .list(_, let items): return items.map(\.displayText).joined(separator: " ")
        case .equation(let e): return [e.number, e.rawText].compactMap { $0 }.joined(separator: " ")
        case .table(let t): return t.caption.displayText
        case .figure(let f): return f.caption.displayText
        case .code(_, let s): return s
        case .reference(let l, let c): return [l, c.displayText].compactMap { $0 }.joined(separator: " ")
        }
    }
}
