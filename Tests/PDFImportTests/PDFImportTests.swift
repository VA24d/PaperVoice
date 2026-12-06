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

    @Test("BlockBuilder splits bold run-in headings and keeps ordered list paragraphs numbered together")
    func runInHeadingAndOrderedList() {
        let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)

        let runInSpans = [
            ExtractedSpan(text: "Preference Dataset. ", bounds: CGRect(x: 54, y: 650, width: 85, height: 10),
                          fontSize: 10, fontName: "NimbusRomNo9L-Medi", isBold: true, isItalic: false,
                          isMonospace: false, isMathFont: false, isSuperscript: false, isSubscript: false),
            ExtractedSpan(text: "Existing corpora are limited.", bounds: CGRect(x: 139, y: 650, width: 130, height: 10),
                          fontSize: 10, fontName: "NimbusRomNo9L-Regu", isBold: false, isItalic: false,
                          isMonospace: false, isMathFont: false, isSuperscript: false, isSubscript: false),
        ]
        let runInLine = ExtractedLine(
            id: 0, pageIndex: 0, text: runInSpans.map(\.text).joined(), spans: runInSpans,
            bounds: CGRect(x: 54, y: 650, width: 215, height: 10), fontSize: 10,
            fontName: "NimbusRomNo9L-Regu", isBold: false, isRotated: false, insideGraphic: false
        )
        let l1 = makeLine(id: 1, text: "1. Label noise. First item details.", bounds: CGRect(x: 54, y: 620, width: 220, height: 10))
        let l2 = makeLine(id: 2, text: "2. Label quality. Second item details.", bounds: CGRect(x: 54, y: 604, width: 220, height: 10))
        let l3 = makeLine(id: 3, text: "3. Balanced splits. Third item details.", bounds: CGRect(x: 54, y: 588, width: 220, height: 10))

        let page = PageProcessedElements(
            pageIndex: 0,
            pageBounds: pageBounds,
            layout: .singleColumn,
            orderedElements: [runInLine, l1, l2, l3].map { PageElement(bounds: $0.bounds, kind: .line($0)) },
            footnoteMarks: [:]
        )
        let paper = BlockBuilder.buildPaper(
            pages: [page], footnotes: [], bodyFontSize: 10, arxivID: nil,
            pdfMetadataTitle: "R2Vul: Test", fallbackTitle: "Test"
        )
        #expect(paper.blocks.count == 3)
        if case .heading(_, _, let text) = paper.blocks[0].kind {
            #expect(text == "Preference Dataset")
        } else {
            Issue.record("Expected run-in heading at index 0")
        }
        if case .paragraph(let inlines) = paper.blocks[1].kind {
            #expect(inlines.displayText == "Existing corpora are limited.")
        } else {
            Issue.record("Expected paragraph remainder at index 1")
        }
        if case .list(let ordered, let items) = paper.blocks[2].kind {
            #expect(ordered == true)
            #expect(items.count == 3)
            #expect(items[0].displayText.hasPrefix("Label noise."))
            #expect(items[1].displayText.hasPrefix("Label quality."))
            #expect(items[2].displayText.hasPrefix("Balanced splits."))
        } else {
            Issue.record("Expected 3-item ordered list at index 2")
        }
    }
}

@Suite("PDF title cleanup")
struct PDFTitleCleanupTests {
    @Test("Junk metadata titles are dropped; real ones are kept")
    func metadataTitles() {
        #expect(PDFTitleCleanup.usableMetadataTitle("original") == nil)
        #expect(PDFTitleCleanup.usableMetadataTitle("  Untitled ") == nil)
        #expect(PDFTitleCleanup.usableMetadataTitle("draft_v3.docx") == nil)
        #expect(PDFTitleCleanup.usableMetadataTitle("12345") == nil)
        #expect(PDFTitleCleanup.usableMetadataTitle("Microsoft Word - Ignition") == "Ignition")
        #expect(PDFTitleCleanup.usableMetadataTitle("Fundamentals of Astrodynamics") == "Fundamentals of Astrodynamics")
    }

    @Test("File-name fallback drops the import queue prefix and copy suffixes")
    func fileNames() {
        let url = URL(fileURLWithPath: "/tmp/0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0-Ignition!(1).pdf")
        #expect(PDFTitleCleanup.titleFromFileName(url) == "Ignition!")
        #expect(PDFTitleCleanup.titleFromFileName(URL(fileURLWithPath: "/tmp/my_paper.pdf")) == "my paper")
    }
}

@Suite("PDFImport link detection")
struct PDFImportLinkTests {
    private func links(_ inlines: [Inline]) -> [(String, String)] {
        inlines.compactMap { if case .link(let t, let u) = $0 { return (t, u) } else { return nil } }
    }

    @Test("Bare URLs, www hosts and DOIs in PDF text become tappable links; trailing punctuation stays text")
    func urlsBecomeLinks() {
        let inlines = InlineBuilder.buildInlines(fromPlainText:
            "Code is at https://github.com/VA24d/PaperVoice. See www.example.org/a_b, doi:10.1145/3597503.3639117 and arXiv:2504.04699 [3].")
        let found = links(inlines)
        #expect(found.map { $0.0 } == ["https://github.com/VA24d/PaperVoice", "www.example.org/a_b", "doi:10.1145/3597503.3639117", "arXiv:2504.04699"])
        #expect(found.map { $0.1 } == ["https://github.com/VA24d/PaperVoice", "https://www.example.org/a_b",
                                    "https://doi.org/10.1145/3597503.3639117", "https://arxiv.org/abs/2504.04699"])
        // Citations still parse next to links, and the sentence end is plain text.
        #expect(inlines.contains { if case .citation(let d, _) = $0 { return d == "[3]" } else { return false } })
        if case .text(let tail, _)? = inlines.last { #expect(tail == ".") } else { Issue.record("expected trailing text") }
    }

    @Test("Plain prose with dots and colons is not linked")
    func noFalseLinks() {
        let inlines = InlineBuilder.buildInlines(fromPlainText: "We use e.g. Table 1 and ratio 3:1 at 10.5 seconds.")
        #expect(links(inlines).isEmpty)
    }
}

@Suite("PDFImport Post-pass Tests")
struct PDFImportPostPassTests {
    private func para(_ id: String, _ text: String) -> Block {
        Block(id: id, kind: .paragraph([.text(text, style: [])]), role: .body, pageIndex: 0)
    }

    @Test("Paragraph cut by a column break and a float is rejoined; equations stay separate")
    func continuationMerge() {
        let figure = Block(id: "f", kind: .figure(Figure(label: "Figure 1", caption: [.text("Overview.", style: [])])), role: .body, pageIndex: 0)
        let eq = Block(id: "e", kind: .equation(Equation(latex: nil, number: "(1)", rawText: "a = b")), role: .body, pageIndex: 0)
        let blocks = [
            para("p0", "detection accuracy remains low (Ding"),
            figure,
            para("p1", "et al. 2024). We fine-tune stu-"),
            para("p2", "dents at 0.5B."),
            para("p3", "The loss is"),
            eq,
            para("p4", "where n is the batch size."),
        ]
        let merged = BlockBuilder.mergeContinuationParagraphs(blocks: blocks)
        let texts = merged.compactMap { b -> String? in
            if case .paragraph(let inl) = b.kind { return inl.displayText }
            return nil
        }
        #expect(texts == [
            "detection accuracy remains low (Ding et al. 2024). We fine-tune students at 0.5B.",
            "The loss is",
            "where n is the batch size.",
        ])
        #expect(merged.count == 5)
        if case .figure = merged[1].kind {} else { Issue.record("figure should follow the rejoined paragraph") }
    }

    @Test("Small-caps names in body text take the title's mixed-case spelling")
    func smallCapsNames() {
        let blocks = [
            para("p0", "We propose R2VUL, which beats R2VUL1 baselines; R2VULX stays."),
            Block(id: "h", kind: .heading(level: 2, number: "3", text: "R2VUL: Distillation"), role: .body, pageIndex: 0),
        ]
        let fixed = BlockBuilder.restoreSmallCapsNames(blocks: blocks, title: "R2Vul: Learning to Reason")
        if case .paragraph(let inl) = fixed[0].kind {
            #expect(inl.displayText == "We propose R2Vul, which beats R2Vul1 baselines; R2VULX stays.")
        } else { Issue.record("paragraph expected") }
        if case .heading(_, _, let text) = fixed[1].kind { #expect(text == "R2Vul: Distillation") }
    }
    @Test("A table-of-contents 'Appendixes' entry early in a long document does not silence the rest")
    func earlyBackMatterRepaired() {
        func h(_ id: String, _ text: String, _ page: Int, _ role: BlockRole) -> Block {
            Block(id: id, kind: .heading(level: 1, number: nil, text: text), role: role, pageIndex: page)
        }
        func p(_ id: String, _ page: Int, _ role: BlockRole) -> Block {
            Block(id: id, kind: .paragraph([.text("Text.", style: [])]), role: role, pageIndex: page)
        }
        let blocks = [
            h("h0", "Summary", 1, .body), p("p0", 1, .body),
            h("h1", "Appendixes", 2, .appendix), p("p1", 2, .appendix),
            h("h2", "Background", 4, .appendix), p("p2", 5, .appendix),
            h("h3", "Appendix A. Costs", 30, .appendix), p("p3", 31, .appendix),
        ]
        let fixed = BlockBuilder.repairEarlyBackMatter(blocks: blocks)
        #expect(fixed.map(\.role) == [.body, .body, .appendix, .appendix, .body, .body, .appendix, .appendix])
        // Short papers keep their roles untouched.
        let short = blocks.map { b -> Block in var b = b; b.pageIndex = min(b.pageIndex ?? 0, 9); return b }
        #expect(BlockBuilder.repairEarlyBackMatter(blocks: short).map(\.role) == short.map(\.role))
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
        #expect(paper.title.hasPrefix("R2Vul:"))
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

        // Equations (1), (2), (3) on pageIndex 2 with existing PNG images, no false citation equation "(4)"
        let allEquations = paper.blocks.compactMap { block -> Equation? in
            if case .equation(let eq) = block.kind { return eq }
            return nil
        }
        for eq in allEquations {
            if let raw = eq.rawText {
                #expect(!raw.contains("et al."), "False/corrupted equation rawText: \(raw)")
                #expect(!raw.lowercased().hasPrefix("where"), "Equation swallowed 'where': \(raw)")
            }
            #expect(eq.number != "(4)", "Citation/list paragraph misclassified as Equation 4")
        }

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
            if eq.number == "(1)" {
                #expect(eq.rawText?.contains("LORPO") == true)
            } else if eq.number == "(2)" || eq.number == "(3)" {
                // Multi-line stacked equations leave rawText nil and rely on the cropped image
                #expect(eq.rawText == nil)
            }
        }

        // At least 10 tables detected across the paper (main + appendix)
        let allTables = paper.blocks.compactMap { block -> Table? in
            if case .table(let t) = block.kind { return t }
            return nil
        }
        #expect(allTables.count >= 10)

        // Table 1 present with clean PDF cell grid (>= 20 body rows, no merged header text, no OCR typos)
        let table1 = allTables.first { $0.caption.displayText.hasPrefix("Table 1") }
        #expect(table1 != nil)
        if let t1 = table1 {
            #expect(t1.headerRowCount == 1)
            let bodyRows = Array(t1.rows.dropFirst(t1.headerRowCount))
            #expect(bodyRows.count >= 20)
            for row in bodyRows {
                for cell in row {
                    #expect(!cell.content.displayText.contains("Model"), "Header text leaked into body cell: \(cell.content.displayText)")
                }
            }
            let qwen05Row = bodyRows.first { $0.first?.content.displayText.hasPrefix("Qwen2.5-0.5B") == true && $0.contains { $0.content.displayText == "82.80" } }
            #expect(qwen05Row != nil)
            #expect(bodyRows.contains { $0.first?.content.displayText == "Fortify" })
            #expect(bodyRows.contains { $0.first?.content.displayText == "GPT-4o" })
            #expect(bodyRows.contains { $0.count == 1 && $0[0].colSpan > 1 && $0[0].content.displayText == "SAST" })
            #expect(bodyRows.contains { $0.count == 1 && $0[0].colSpan > 1 && $0[0].content.displayText == "LLM baselines" })
        }

        // Run-in headings split cleanly from paragraph body
        let headingTexts = paper.blocks.compactMap { block -> String? in
            if case .heading(_, _, let text) = block.kind { return text }
            return nil
        }
        #expect(headingTexts.contains("Preference Dataset"))
        #expect(headingTexts.contains("External Test Set"))
        #expect(headingTexts.contains("Teacher and Student LLMs"))
        #expect(headingTexts.contains("Model Calibration"))
        #expect(headingTexts.contains { $0.lowercased() == "r2vul vs. sast and llm baselines" })

        let prefPara = paper.blocks.compactMap { block -> String? in
            if case .paragraph(let inlines) = block.kind { return inlines.displayText }
            return nil
        }.first { $0.hasPrefix("Existing VD corpora") }
        #expect(prefPara != nil)

        // Numbered list on pageIndex 3 keeps all 3 items in one ordered list
        let page3Lists = paper.blocks.compactMap { block -> [String]? in
            guard block.pageIndex == 3, case .list(true, let items) = block.kind else { return nil }
            return items.map(\.displayText)
        }
        #expect(page3Lists.contains { items in
            items.count == 3
                && items[0].hasPrefix("Label noise.")
                && items[1].hasPrefix("Label quality.")
                && items[2].hasPrefix("Balanced and imbalanced splits.")
        })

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

            let tableCount = paper.blocks.filter {
                if case .table = $0.kind { return true }
                return false
            }.count
            if pdfURL.lastPathComponent.hasPrefix("05_Desc2Fix") {
                #expect(tableCount >= 15, "Expected >= 15 tables in Desc2Fix, got \(tableCount)")
            } else if pdfURL.lastPathComponent.hasPrefix("09_VulTrial") {
                #expect(tableCount >= 6, "Expected >= 6 tables in VulTrial, got \(tableCount)")
            }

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
