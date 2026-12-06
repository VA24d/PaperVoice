import CoreGraphics
import Foundation
import PaperModel
import Testing
@testable import PDFImport

private func bookLine(
    id: Int, page: Int = 1, _ text: String, y: CGFloat, size: CGFloat = 10,
    bold: Bool = false, x: CGFloat = 54, width: CGFloat = 300
) -> ExtractedLine {
    let bounds = CGRect(x: x, y: y, width: width, height: size)
    let span = ExtractedSpan(
        text: text, bounds: bounds, fontSize: size, fontName: "Times-Roman", isBold: bold, isItalic: false,
        isMonospace: false, isMathFont: false, isSuperscript: false, isSubscript: false)
    return ExtractedLine(
        id: id, pageIndex: page, text: text, spans: [span], bounds: bounds, fontSize: size,
        fontName: "Times-Roman", isBold: bold, isRotated: false, insideGraphic: false)
}

/// Page 0 is an empty cover so the content page is not treated as front matter.
private func buildBook(_ contentLines: [ExtractedLine], bodySize: CGFloat = 10, pageCount: Int = 2) -> Paper {
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
    var pages = [PageProcessedElements(pageIndex: 0, pageBounds: bounds, layout: .singleColumn, orderedElements: [], footnoteMarks: [:])]
    pages.append(PageProcessedElements(
        pageIndex: 1, pageBounds: bounds, layout: .singleColumn,
        orderedElements: contentLines.map { PageElement(bounds: $0.bounds, kind: .line($0)) }, footnoteMarks: [:]))
    return BlockBuilder.buildPaper(pages: pages, footnotes: [], bodyFontSize: bodySize, arxivID: nil, fallbackTitle: "Book")
}

private func headings(_ paper: Paper) -> [String] {
    paper.blocks.compactMap { if case .heading(_, _, let t) = $0.kind { return t } else { return nil } }
}

private let bodyText = "The aircraft rolled out onto the runway and the engines spooled up slowly."

@Suite("Book parsing")
struct BookParsingTests {
    @Test("A heading wrapped over two lines is one heading")
    func wrappedHeadingMerges() {
        let paper = buildBook([
            bookLine(id: 1, "High Desert Flight Research –", y: 500, size: 18),
            bookLine(id: 2, "Edwards, California", y: 478, size: 18),
            bookLine(id: 3, bodyText, y: 440),
        ])
        #expect(headings(paper) == ["High Desert Flight Research – Edwards, California"])
    }

    @Test("A lowercase continuation line joins the heading above it")
    func lowercaseContinuationMerges() {
        let paper = buildBook([
            bookLine(id: 1, "The Smell", y: 500, size: 18),
            bookLine(id: 2, "of Kerosene:", y: 478, size: 18),
            bookLine(id: 3, bodyText, y: 440),
        ])
        #expect(headings(paper) == ["The Smell of Kerosene:"])
    }

    @Test("Two headings far apart or of different sizes stay separate")
    func distinctHeadingsStaySeparate() {
        let paper = buildBook([
            bookLine(id: 1, "Wings of Gold", y: 500, size: 18),
            bookLine(id: 2, "Roots", y: 470, size: 14),
            bookLine(id: 3, bodyText, y: 440),
            bookLine(id: 4, "Penn State", y: 400, size: 14),
            bookLine(id: 5, "Joining the Navy", y: 330, size: 14),
        ])
        #expect(headings(paper) == ["Wings of Gold", "Roots", "Penn State", "Joining the Navy"])
    }

    @Test("A definition epigraph in a large font is body text, not two headings")
    func epigraphIsNotHeading() {
        let paper = buildBook([
            bookLine(id: 1, "odyssey – n., a long journey containing a", y: 500, size: 16),
            bookLine(id: 2, "lot of exciting or dangerous events", y: 480, size: 16),
            bookLine(id: 3, bodyText, y: 440),
        ])
        #expect(headings(paper).isEmpty)
        let text = paper.blocks.compactMap { b -> String? in
            if case .paragraph(let inl) = b.kind {
                return inl.map { if case .text(let s, _) = $0 { return s } else { return "" } }.joined()
            }
            return nil
        }.joined(separator: "\n")
        #expect(text.contains("odyssey"))
        #expect(text.contains("lot of exciting"))
    }

    @Test("OCR and figure debris is not a heading")
    func debrisIsNotHeading() {
        let paper = buildBook([
            bookLine(id: 1, "I I", y: 500, size: 16),
            bookLine(id: 2, "_ /Pey/Cp", y: 470, size: 16),
            bookLine(id: 3, "F = - GMm r", y: 440, size: 16),
            bookLine(id: 4, bodyText, y: 400),
        ])
        #expect(headings(paper).isEmpty)
    }

    @Test("Heading plausibility rules")
    func plausibility() {
        #expect(BlockBuilder.isPlausibleHeadingText("Wings of Gold"))
        #expect(BlockBuilder.isPlausibleHeadingText("3.2 Benchmark Construction"))
        #expect(BlockBuilder.isPlausibleHeadingText("Roots – Western Pennsylvania"))
        #expect(BlockBuilder.isPlausibleHeadingText("Stage CQ, Carrier Qualification"))
        #expect(!BlockBuilder.isPlausibleHeadingText("lot of exciting or dangerous events"))
        #expect(!BlockBuilder.isPlausibleHeadingText("Equation (2.7-11) may be considered as a true operator"))
        #expect(!BlockBuilder.isPlausibleHeadingText("In the first place, we wish to note that the orbit is circular"))
        #expect(!BlockBuilder.isPlausibleHeadingText("O"))
    }

    @Test("A page set entirely in a larger OCR size produces no headings")
    func largerPageBodySizeIsNotHeadings() {
        let lines = (0..<8).map { i in
            bookLine(id: i, "This sentence number \(i) is body text on a page.", y: CGFloat(540 - i * 16), size: 12)
        }
        let paper = buildBook(lines, bodySize: 9.5)
        #expect(headings(paper).isEmpty)
    }

    @Test("A numbered run-in heading splits at the first period")
    func numberedRunInSplits() {
        let paper = buildBook([
            bookLine(id: 1, "1.3.2 The Equation of Relative Motion. Before we may apply Kepler's laws", y: 500),
            bookLine(id: 2, "to a vehicle we must first write the differential equation.", y: 488),
        ])
        guard case .heading(let level, let number, let text) = paper.blocks.first?.kind else {
            Issue.record("Expected a heading first"); return
        }
        #expect(level == 3)
        #expect(number == "1.3.2")
        #expect(text == "The Equation of Relative Motion")
        #expect(paper.blocks.count == 2)
    }

    @Test("Chapter-title running headers repeating across a chapter are removed, the chapter opener is kept")
    func runningHeadersRemoved() {
        let size = CGSize(width: 400, height: 600)
        var pages: [ExtractedPage] = []
        for p in 0..<40 {
            var lines = [bookLine(id: 1, page: p, bodyText, y: 300)]
            if (10..<16).contains(p) {
                lines.append(bookLine(id: 2, page: p, "Wings of Gold", y: 570, size: 8))
            }
            if p == 10 {
                lines.append(bookLine(id: 3, page: p, "Wings of Gold", y: 570, size: 24))
                lines.removeAll { $0.id == 2 }
            }
            pages.append(ExtractedPage(
                pageIndex: p, pageBounds: CGRect(origin: .zero, size: size), lines: lines,
                textOps: [], xobjects: [], vectorClusters: [], horizontalRules: []))
        }
        let (filtered, _) = FurnitureFilter.filter(pages: pages)
        let remaining = filtered.flatMap { $0.lines }.filter { $0.text == "Wings of Gold" }
        #expect(remaining.count == 1)
        #expect(remaining.first?.fontSize == 24)
    }
}

private let kerosenePath = "/Users/va/Downloads/Books-1/Books/Kerosene (Mallick)(1).pdf"
private let ignitionPath = "/Users/va/Downloads/Books-1/Books/Rocketry/Ignition!(1).pdf"
private let astrodynamicsPath = "/Users/va/Downloads/Books-1/Books/Space & astronomy_(1)/Astrophysics_/Bate, Mueller, and White - Fundamentals of Astrodynamics.pdf"

private func importBook(_ path: String) async throws -> Paper {
    let assets = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return try await PDFImporter().importPaper(pdfURL: URL(fileURLWithPath: path), assetsDir: assets)
}

@Suite("Book corpus (skips when the PDFs are missing)")
struct BookCorpusTests {
    @Test("Kerosene: wrapped headings merged, epigraph is not a heading, running headers gone",
          .enabled(if: FileManager.default.fileExists(atPath: kerosenePath)))
    func kerosene() async throws {
        let paper = try await importBook(kerosenePath)
        let hs = headings(paper)
        #expect(hs.contains("High Desert Flight Research – Edwards, California"))
        #expect(!hs.contains { $0.hasPrefix("odyssey") || $0.hasPrefix("lot of exciting") })
        #expect(!hs.contains { $0.first?.isLowercase == true })
        #expect(hs.contains("Wings of Gold"))
        #expect(hs.contains("Roots – Western Pennsylvania"))
        // The title is not repeated as a heading on every half-title page.
        #expect(hs.filter { $0 == "The Smell of Kerosene" }.count <= 1)
        let runningHeads = paper.blocks.filter {
            if case .paragraph(let inl) = $0.kind, inl.count == 1, case .text(let s, _) = inl[0] {
                return s == "Wings of Gold" || s == "Smell of Kerosene"
            }
            return false
        }
        #expect(runningHeads.count <= 2)
    }

    @Test("Ignition: no debris or lowercase headings, wrapped headings merged",
          .enabled(if: FileManager.default.fileExists(atPath: ignitionPath)))
    func ignition() async throws {
        let hs = headings(try await importBook(ignitionPath))
        #expect(hs.contains("Halogens and Politics and Deep Space"))
        #expect(!hs.contains { $0.first?.isLowercase == true })
        #expect(!hs.contains { $0.filter(\.isLetter).count < 3 && $0 != "I" && $0.count < 3 })
    }

    @Test("Astrodynamics (scanned): body text in a larger OCR size is not turned into headings",
          .enabled(if: FileManager.default.fileExists(atPath: astrodynamicsPath)))
    func astrodynamics() async throws {
        let hs = headings(try await importBook(astrodynamicsPath))
        #expect(hs.count < 400)
        #expect(hs.contains { $0.hasPrefix("The Equation of Relative Motion") })
    }
}
