import Foundation
import Testing
import PaperModel
import SpeechScript
import ArxivImport
@testable import Annotations

// MARK: - Fixtures

private func makeRichSamplePaper(id: UUID = UUID()) -> Paper {
    let blocks: [Block] = [
        Block(id: "h1", kind: .heading(level: 1, number: "1", text: "Introduction"), role: .body),
        Block(id: "p1", kind: .paragraph([
            .text("We study "),
            .text("supervised fine-tuning (SFT)"),
            .text(" for naïve vulnerability detection. See "),
            .crossRef(display: "Figure 1", targetBlockID: "fig1"),
            .text(" and "),
            .crossRef(display: "Table 1", targetBlockID: "tbl1"),
            .text(". Notice that SFT improves recall."),
            .footnoteRef(footnoteID: "fn1", mark: "1")
        ]), role: .body),
        Block(id: "p2", kind: .paragraph([
            .text("In "),
            .text("Smith et al."),
            .text(" (2024), the loss is "),
            .math(latex: #"\sum_i x_i"#, fallbackText: "∑ᵢ xᵢ"),
            .text(" across all "),
            .text("0.05"),
            .text(" thresholds. Another sentence follows here.")
        ]), role: .body),
        Block(id: "eq1", kind: .equation(Equation(
            latex: #"\mathcal{L}_{\text{SFT}} = -\frac{1}{n}\sum_i \log P(y_i \mid x_i)"#,
            number: "(1)",
            rawText: nil
        )), role: .body),
        Block(id: "list1", kind: .list(ordered: true, items: [
            [.text("First step applies SFT on curated examples.")],
            [.text("Second step evaluates "), .math(latex: #"\alpha + \beta"#, fallbackText: "α + β"), .text(" stability.")]
        ]), role: .body),
        Block(id: "fig1", kind: .figure(Figure(
            label: "Figure 1",
            caption: [.text("Overview of the SFT reasoning pipeline.")],
            imagePaths: ["img/fig1.png"]
        )), role: .body),
        Block(id: "tbl1", kind: .table(Table(
            label: "Table 1",
            caption: [.text("Macro-F1 comparison across models.")],
            rows: [
                [
                    TableCell(content: [.text("Model")], isHeader: true, colSpan: 1, rowSpan: 2),
                    TableCell(content: [.text("Scores")], isHeader: true, colSpan: 2, rowSpan: 1)
                ],
                [
                    TableCell(content: [.text("Python")], isHeader: true),
                    TableCell(content: [.text("Macro-F1")], isHeader: true)
                ],
                [
                    TableCell(content: [.text("Baseline")]),
                    TableCell(content: [.text("71.2")]),
                    TableCell(content: [.text("70.5")])
                ],
                [
                    TableCell(content: [.text("R2Vul (SFT)")]),
                    TableCell(content: [.text("84.1")]),
                    TableCell(content: [.text("82.8")])
                ]
            ],
            headerRowCount: 2,
            notes: [[.text("All scores averaged over three runs.")]]
        )), role: .body),
        Block(id: "h2", kind: .heading(level: 1, number: "2", text: "Evaluation"), role: .body),
        Block(id: "p3", kind: .paragraph([
            .text("Results appear in the benchmark."),
            .text(" Another sentence follows here.")
        ]), role: .body),
        Block(id: "code1", kind: .code(caption: [.text("Algorithm 1: Training loop")], text: "for x in batch:\n    loss = compute(x)"), role: .body),
        Block(id: "ref1", kind: .reference(label: "[1]", content: [.text("Smith et al., Security Benchmarks, 2024.")]), role: .references)
    ]

    let footnotes = [
        Footnote(id: "fn1", mark: "1", content: [.text("Common Weaknesses Enumeration taxonomy.")])
    ]

    return Paper(
        id: id,
        title: "Structured Reasoning for Vulnerability Detection",
        authors: ["Ada Lovelace", "Alan Turing"],
        arxivID: "2504.99999",
        source: .arxivHTML,
        blocks: blocks,
        footnotes: footnotes
    )
}

private func loadArxivFixturePaper(id: String) throws -> Paper {
    let thisFile = URL(fileURLWithPath: #filePath)
    let repoRoot = thisFile
        .deletingLastPathComponent() // AnnotationsTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // repo root
    let fixtureURL = repoRoot
        .appendingPathComponent("Tests")
        .appendingPathComponent("ArxivImportTests")
        .appendingPathComponent("Fixtures")
        .appendingPathComponent("\(id).html")
    let html = try String(contentsOf: fixtureURL, encoding: .utf8)
    let baseURL = URL(string: "https://arxiv.org/html/\(id)")!
    return try ArxivImporter.parse(html: html, baseURL: baseURL, arxivID: id)
}

// MARK: - Anchor Tests

@Suite("AnnotationAnchor & Re-anchoring")
struct AnnotationAnchorTests {

    @Test("Atomic inline math expansion expands partial offsets to whole formula")
    func atomicInlineMathExpansion() throws {
        let paper = makeRichSamplePaper()
        // p2 inline 3 is .math(latex: "\\sum_i x_i", fallbackText: "∑ᵢ xᵢ") (length 5)
        let start = BlockTextPosition(blockID: "p2", inline: 3, offset: 1)
        let end = BlockTextPosition(blockID: "p2", inline: 3, offset: 3)

        let anchor = try #require(AnnotationAnchor.make(from: start, to: end, in: paper))
        #expect(anchor.start.position.inline == 3)
        #expect(anchor.start.position.offset == 0)
        #expect(anchor.end.position.inline == 3)
        #expect(anchor.end.position.offset == "∑ᵢ xᵢ".count)
        #expect(anchor.textQuote.exact == "∑ᵢ xᵢ")
        #expect(anchor.textQuote.prefix.count <= 32)
        #expect(anchor.textQuote.suffix.count <= 32)
        #expect(anchor.textQuote.prefix.hasSuffix("the loss is "))
    }

    @Test("Display equation, figure, and code blocks select as whole units")
    func atomicWholeBlockUnits() throws {
        let paper = makeRichSamplePaper()

        let eqAnchor = try #require(AnnotationAnchor.make(
            from: BlockTextPosition(blockID: "eq1", inline: 0, offset: 2),
            to: BlockTextPosition(blockID: "eq1", inline: 0, offset: 5),
            in: paper
        ))
        #expect(eqAnchor.wholeBlock)
        #expect(eqAnchor.textQuote.exact.contains(#"\mathcal{L}_{\text{SFT}}"#))

        let figAnchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "fig1", in: paper))
        #expect(figAnchor.wholeBlock)
        #expect(figAnchor.textQuote.exact.contains("SFT reasoning pipeline"))

        let codeAnchor = try #require(AnnotationAnchor.make(
            from: BlockTextPosition(blockID: "code1", inline: 0, offset: 0),
            to: BlockTextPosition(blockID: "code1", inline: 0, offset: 3),
            in: paper
        ))
        #expect(codeAnchor.wholeBlock)
        #expect(codeAnchor.textQuote.exact.contains("loss = compute(x)"))
    }

    @Test("Table ranges support single cell, row, column with colSpan/rowSpan, and rectangular block")
    func tableCellSelections() throws {
        let paper = makeRichSamplePaper()

        let cellAnchor = try #require(AnnotationAnchor.makeTableRegion(
            blockID: "tbl1",
            region: .singleCell(row: 3, column: 2),
            in: paper
        ))
        #expect(cellAnchor.tableRegion == .singleCell(row: 3, column: 2))
        #expect(cellAnchor.textQuote.exact == "82.8")

        let rowAnchor = try #require(AnnotationAnchor.makeTableRegion(
            blockID: "tbl1",
            region: .row(3, columnCount: 3),
            in: paper
        ))
        #expect(rowAnchor.textQuote.exact == "R2Vul (SFT) | 84.1 | 82.8")

        // Column 1 spans "Scores" header (colSpan 2), "Python" (row 1), "71.2" (row 2), "84.1" (row 3)
        let colAnchor = try #require(AnnotationAnchor.makeTableRegion(
            blockID: "tbl1",
            region: .column(1, rowCount: 4),
            in: paper
        ))
        #expect(colAnchor.textQuote.exact.contains("Scores"))
        #expect(colAnchor.textQuote.exact.contains("Python"))
        #expect(colAnchor.textQuote.exact.contains("71.2"))
        #expect(colAnchor.textQuote.exact.contains("84.1"))

        let rectAnchor = try #require(AnnotationAnchor.makeTableRegion(
            blockID: "tbl1",
            region: .rect(startRow: 2, endRow: 3, startColumn: 1, endColumn: 2),
            in: paper
        ))
        #expect(rectAnchor.textQuote.exact == "71.2 | 70.5\n84.1 | 82.8")
    }

    @Test("Multi-block range follows reading order (including relocated floats) and reverses swapped endpoints")
    func multiBlockReadingOrder() throws {
        let paper = makeRichSamplePaper()
        // In reading order, fig1 and tbl1 move right after p1 (before p2)!
        let ordered = paper.inReadingOrder()
        let orderedIDs = ordered.blocks.map(\.id)
        let p1Idx = try #require(orderedIDs.firstIndex(of: "p1"))
        let fig1Idx = try #require(orderedIDs.firstIndex(of: "fig1"))
        let p2Idx = try #require(orderedIDs.firstIndex(of: "p2"))
        #expect(p1Idx < fig1Idx && fig1Idx < p2Idx)

        // Pass endpoints in reverse order: from p2 back to p1 (crosses fig1 and tbl1)
        let anchor = try #require(AnnotationAnchor.make(
            from: BlockTextPosition(blockID: "p2", inline: 0, offset: 3),
            to: BlockTextPosition(blockID: "p1", inline: 1, offset: 0),
            in: paper
        ))
        #expect(anchor.start.blockID == "p1")
        #expect(anchor.end.blockID == "p2")

        let segments = anchor.resolvedSegments(in: paper)
        let segIDs = segments.map(\.blockID)
        #expect(segIDs == ["p1", "fig1", "tbl1", "p2"])
    }

    @Test("Re-anchoring disambiguates duplicate quotes by prefix/suffix and falls back to fuzzy matching")
    func reanchoringAndFuzzyFallback() throws {
        let paper = makeRichSamplePaper()
        // "Another sentence follows here." appears in both p2 and p3!
        let p3Start = BlockTextPosition(blockID: "p3", inline: 1, offset: 1)
        let p3End = BlockTextPosition(blockID: "p3", inline: 1, offset: 31)
        let original = try #require(AnnotationAnchor.make(from: p3Start, to: p3End, in: paper))
        #expect(original.textQuote.exact == "Another sentence follows here.")

        // Re-import renames all block IDs and inserts an extra paragraph before p3
        var reimportedBlocks = paper.blocks.map { block in
            Block(id: "new-\(block.id)", kind: block.kind, role: block.role, pageIndex: block.pageIndex)
        }
        reimportedBlocks.insert(
            Block(id: "extra", kind: .paragraph([.text("Inserted commentary.")]), role: .body),
            at: 0
        )
        let reimported = Paper(
            id: paper.id,
            title: paper.title,
            authors: paper.authors,
            source: paper.source,
            blocks: reimportedBlocks,
            footnotes: paper.footnotes
        )

        let exactResult = original.reattach(to: reimported)
        #expect(exactResult.confidence == .exactQuote)
        #expect(exactResult.anchor.start.blockID == "new-p3")

        // Fuzzy fallback: modify characters in a unique sentence on re-import
        let uniqueStart = BlockTextPosition(blockID: "p3", inline: 0, offset: 0)
        let uniqueEnd = BlockTextPosition(blockID: "p3", inline: 0, offset: 32)
        let uniqueAnchor = try #require(AnnotationAnchor.make(from: uniqueStart, to: uniqueEnd, in: paper))
        #expect(uniqueAnchor.textQuote.exact == "Results appear in the benchmark.")

        var fuzzyBlocks = reimportedBlocks
        if let idx = fuzzyBlocks.firstIndex(where: { $0.id == "new-p3" }) {
            fuzzyBlocks[idx] = Block(
                id: "new-p3",
                kind: .paragraph([
                    .text("Result appear in the benchmarks."),
                    .text(" Another sentence follows here.")
                ]),
                role: .body
            )
        }
        let fuzzyPaper = Paper(id: paper.id, title: paper.title, source: paper.source, blocks: fuzzyBlocks)
        let fuzzyResult = uniqueAnchor.reattach(to: fuzzyPaper)
        if case .fuzzyQuote(let score) = fuzzyResult.confidence {
            #expect(score >= 0.70)
            #expect(fuzzyResult.anchor.start.blockID == "new-p3")
        } else {
            Issue.record("Expected fuzzyQuote confidence, got \(fuzzyResult.confidence)")
        }
    }
}

// MARK: - Persistence & Sync Merge Tests

@Suite("Annotation Persistence & Sync")
struct AnnotationPersistenceTests {

    @Test("Atomic JSON save/load and last-writer-wins tombstone merge")
    func persistenceAndMerge() throws {
        let paper = makeRichSamplePaper()
        let anchor1 = try #require(AnnotationAnchor.makeWholeBlock(blockID: "eq1", in: paper))
        let anchor2 = try #require(AnnotationAnchor.makeWholeBlock(blockID: "fig1", in: paper))

        let t0 = Date(timeIntervalSince1970: 1_000)
        let t1 = Date(timeIntervalSince1970: 2_000)
        let t2 = Date(timeIntervalSince1970: 3_000)

        let idA = UUID()
        let idB = UUID()
        let idC = UUID()

        let localA = Annotation(id: idA, paperID: paper.id, anchor: anchor1, kind: .highlight(.yellow), note: "Old note", createdAt: t0, updatedAt: t0)
        let remoteA = Annotation(id: idA, paperID: paper.id, anchor: anchor1, kind: .underline(.blue), note: "Updated note", drawingData: Data([1, 2, 3]), tags: ["loss"], createdAt: t0, updatedAt: t1)

        let localB = Annotation(id: idB, paperID: paper.id, anchor: anchor2, kind: .highlight(.green), createdAt: t0, updatedAt: t0)
        let remoteC = Annotation(id: idC, paperID: paper.id, anchor: anchor2, kind: .highlight(.pink), createdAt: t0, updatedAt: t2)

        var localDoc = PaperAnnotationsDocument(paperID: paper.id, annotations: [localA, localB])
        var remoteDoc = PaperAnnotationsDocument(paperID: paper.id, annotations: [remoteA])
        remoteDoc.delete(id: idB, at: t1) // Deleted on remote after localB.updatedAt
        remoteDoc.upsert(remoteC)
        localDoc.delete(id: idC, at: t1) // Deleted on local BEFORE remoteC was updated at t2 -> remoteC survives!

        let merged = PaperAnnotationsDocument.merge(localDoc, remoteDoc)
        #expect(merged.annotations.count == 2)
        let mergedA = try #require(merged.annotations.first { $0.id == idA })
        #expect(mergedA.note == "Updated note")
        #expect(mergedA.kind == .underline(.blue))
        #expect(mergedA.drawingData == Data([1, 2, 3]))
        #expect(!merged.annotations.contains { $0.id == idB })
        #expect(merged.deleted.contains { $0.id == idB })
        #expect(merged.annotations.contains { $0.id == idC })

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pv-annot-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try AnnotationStorage.save(merged, to: tempDir)
        let reloaded = try #require(AnnotationStorage.load(from: tempDir))
        #expect(reloaded == merged)
    }
}

// MARK: - Sentence Range Tests

@Suite("SentenceRangeResolver")
struct SentenceRangeResolverTests {

    @Test("Sentence boundaries handle abbreviations, decimals, inline math, and match SpeechScriptBuilder")
    func sentenceBoundariesAndSpeechScriptParity() async throws {
        let paper = makeRichSamplePaper()

        // Tap inside "0.05" in p2 (should NOT split at "et al." or "0.05")
        let pos = BlockTextPosition(blockID: "p2", inline: 4, offset: 2)
        let sentence = try #require(SentenceRangeResolver.sentenceAnchor(at: pos, in: paper))
        #expect(sentence.textQuote.exact.contains("Smith et al."))
        #expect(sentence.textQuote.exact.contains("∑ᵢ xᵢ"))
        #expect(sentence.textQuote.exact.contains("0.05 thresholds."))
        #expect(!sentence.textQuote.exact.contains("Another sentence"))

        // Parity with SpeechScriptBuilder
        var settings = SpeechSettings()
        settings.readReferences = false
        let utterances = await SpeechScriptBuilder(settings: settings).build(paper: paper)
        let p2Utterances = utterances.filter { $0.blockID == "p2" }
        #expect(p2Utterances.count == 2)

        let utt0Anchor = try #require(SentenceRangeResolver.anchor(for: p2Utterances[0], in: paper))
        #expect(utt0Anchor.start == sentence.start)
        #expect(utt0Anchor.end == sentence.end)

        // List item sentence + inline math
        let listPos = BlockTextPosition(blockID: "list1", item: 1, inline: 1, offset: 1)
        let listSent = try #require(SentenceRangeResolver.sentenceAnchor(at: listPos, in: paper))
        #expect(listSent.textQuote.exact == "Second step evaluates α + β stability.")
    }
}

// MARK: - Search & Export Tests

@Suite("PaperSearchIndex, LibrarySearchIndex & MarkdownExporter")
struct SearchAndExportTests {

    @Test("In-paper search finds display text, table cells with row/col, captions, footnotes, LaTeX, spoken math, and abbreviations")
    func inPaperSearchCapabilities() throws {
        let paper = makeRichSamplePaper()
        let index = PaperSearchIndex(paper: paper)

        // 1. LaTeX command search ("\sum") finds both inline math and display equation
        let latexHits = index.search(#"\sum"#)
        #expect(latexHits.contains { $0.blockID == "p2" && $0.source == .inlineMathLatex })
        #expect(latexHits.contains { $0.blockID == "eq1" && $0.source == .equationLatex })

        // 2. Spoken math search ("sum over i") finds both inline math and display equation
        let spokenHits = index.search("sum over i")
        #expect(spokenHits.contains { $0.blockID == "p2" && $0.source == .inlineMathSpoken })
        #expect(spokenHits.contains { $0.blockID == "eq1" && $0.source == .equationSpoken })

        // 3. Abbreviation-expanded search ("supervised fine-tuning" finds "SFT" in body, list, caption, table cell)
        let abbrevHits = index.search("supervised fine-tuning")
        #expect(abbrevHits.contains { $0.blockID == "p1" && $0.matchedViaAbbreviation })
        #expect(abbrevHits.contains { $0.blockID == "list1" && $0.matchedViaAbbreviation })
        #expect(abbrevHits.contains { $0.blockID == "fig1" && $0.source == .caption && $0.matchedViaAbbreviation })
        #expect(abbrevHits.contains { $0.blockID == "tbl1" && $0.source == .tableCell(row: 3, column: 0) })

        // 4. Table cell exact row/col
        let cellHits = index.search("82.8")
        let tblHit = try #require(cellHits.first { $0.blockID == "tbl1" })
        #expect(tblHit.source == .tableCell(row: 3, column: 2))
        #expect(tblHit.anchor.start.position.row == 3)
        #expect(tblHit.anchor.start.column == 2)

        // 5. Footnote search
        let fnHits = index.search("Weaknesses Enumeration")
        #expect(fnHits.contains {
            if case .footnote(let id, _) = $0.source { return id == "fn1" }
            return false
        })

        // 6. Diacritic & case insensitive ("naive" finds "naïve")
        let diacriticHits = index.search("NAIVE")
        #expect(diacriticHits.contains { $0.blockID == "p1" })

        // 7. Whole word ("step" matches "step", not "steps"; "eval" does NOT match "evaluates" with wholeWord: true)
        let wholeHits = index.search("eval", options: PaperSearchOptions(wholeWord: true))
        #expect(!wholeHits.contains { $0.blockID == "list1" })
        let subHits = index.search("eval", options: PaperSearchOptions(wholeWord: false))
        #expect(subHits.contains { $0.blockID == "list1" })
    }

    @Test("SQLite FTS5 library search indexes 400+ papers incrementally and searches notes, titles, and formulas fast")
    func libraryWideFTS5SearchAndScale() async throws {
        let tempDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("pv-fts-test-\(UUID().uuidString)/library.sqlite")
        defer { try? FileManager.default.removeItem(at: tempDB.deletingLastPathComponent()) }

        let index = try LibrarySearchIndex(databaseURL: tempDB)
        let rich = makeRichSamplePaper()
        let noteAnchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "eq1", in: rich))
        let noteAnnotation = Annotation(
            paperID: rich.id,
            anchor: noteAnchor,
            kind: .highlight(.yellow),
            note: "Key distillation loss for vulnerability reasoning",
            tags: ["orpo", "distillation"]
        )

        // Build 400 synthetic papers + our rich paper
        var papers: [Paper] = [rich]
        for i in 1...400 {
            papers.append(Paper(
                title: "Benchmark Study Number \(i) on Automated Program Repair",
                authors: ["Author \(i)"],
                source: .arxivHTML,
                blocks: [
                    Block(id: "b1", kind: .paragraph([
                        .text("Paper \(i) evaluates static analysis and neural patch generation on C and Java projects.")
                    ]))
                ]
            ))
        }

        let syncResult = try await index.syncLibrary(
            papers: papers,
            annotationsByPaperID: [rich.id: [noteAnnotation]]
        )
        #expect(syncResult.indexedCount == 401)
        #expect(await (try index.indexedPaperIDs()).count == 401)

        // Second sync with no changes must do zero re-indexing
        let noopResult = try await index.syncLibrary(
            papers: papers,
            annotationsByPaperID: [rich.id: [noteAnnotation]]
        )
        #expect(noopResult.indexedCount == 0)
        #expect(noopResult.removedCount == 0)

        // Search annotation notes
        let noteHits = try await index.search(query: "distillation reasoning")
        #expect(noteHits.contains { $0.paperID == rich.id && $0.source == .note })

        // Search formula spoken text across library
        let mathHits = try await index.search(query: "sum over i")
        #expect(mathHits.contains { $0.paperID == rich.id })

        // Search abbreviation expansion across library
        let abbrevHits = try await index.search(query: "supervised fine-tuning")
        #expect(abbrevHits.contains { $0.paperID == rich.id })

        // Measure search latency across 401 papers
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            _ = try await index.search(query: "patch generation")
        }
        #expect(elapsed < .milliseconds(250))

        // Delete one paper and sync -> removed cleanly
        papers.removeLast()
        let pruneResult = try await index.syncLibrary(
            papers: papers,
            annotationsByPaperID: [rich.id: [noteAnnotation]]
        )
        #expect(pruneResult.removedCount == 1)
    }

    @Test("Markdown exporter outputs section headings, $LaTeX$ formulas, and table cells as text")
    func markdownExport() throws {
        let paper = makeRichSamplePaper()
        let p2Sent = try #require(SentenceRangeResolver.sentenceAnchor(
            at: BlockTextPosition(blockID: "p2", inline: 3, offset: 0),
            in: paper
        ))
        let eqAnchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "eq1", in: paper))
        let rowAnchor = try #require(AnnotationAnchor.makeTableRegion(
            blockID: "tbl1",
            region: .row(3, columnCount: 3),
            in: paper
        ))

        let annotations = [
            Annotation(paperID: paper.id, anchor: p2Sent, kind: .highlight(.yellow), note: "Check threshold.", tags: ["loss"]),
            Annotation(paperID: paper.id, anchor: eqAnchor, kind: .highlight(.blue), drawingData: Data([0x01])),
            Annotation(paperID: paper.id, anchor: rowAnchor, kind: .underline(.green), note: "Best model.")
        ]

        let md = MarkdownExporter.export(paper: paper, annotations: annotations)
        #expect(md.contains("# \(paper.title)"))
        #expect(md.contains("## 1 Introduction"))
        #expect(md.contains(#"$\sum_i x_i$"#))
        #expect(md.contains(#"\mathcal{L}_{\text{SFT}}"#))
        #expect(md.contains("| R2Vul (SFT) | 84.1 | 82.8 |"))
        #expect(md.contains("Check threshold."))
        #expect(md.contains("[Handwritten Pencil note attached]"))
        #expect(md.contains("#loss"))
    }
}

// MARK: - Real arXiv Fixture Tests (2504.04699 R2Vul)

@Suite("R2Vul Real Fixture Annotations & Search")
struct R2VulAnnotationTests {

    @Test("R2Vul fixture supports sentence highlighting, Table 1 cells, equations, search, and export")
    func r2vulEndToEnd() async throws {
        let paper = try loadArxivFixturePaper(id: "2504.04699")
        let ordered = paper.inReadingOrder()

        // Find Table 1 block
        let table1Block = try #require(ordered.blocks.first { block in
            if case .table(let t) = block.kind { return t.label == "Table 1" }
            return false
        })
        let tblRowAnchor = try #require(AnnotationAnchor.makeTableRegion(
            blockID: table1Block.id,
            region: .row(1, columnCount: 7),
            in: ordered
        ))
        #expect(!tblRowAnchor.textQuote.exact.isEmpty)

        // Find Equation (2)
        let eq2Block = try #require(ordered.blocks.first { block in
            if case .equation(let eq) = block.kind { return eq.number == "(2)" }
            return false
        })
        let eq2Anchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: eq2Block.id, in: ordered))
        #expect(eq2Anchor.wholeBlock)

        // Sentence anchor from SpeechScriptBuilder utterance
        var settings = SpeechSettings()
        settings.readReferences = false
        let utterances = await SpeechScriptBuilder(settings: settings).build(paper: ordered)
        let firstBodyUtterance = try #require(utterances.first { $0.kind == .body && $0.start != nil && $0.end != nil })
        let uttAnchor = try #require(SentenceRangeResolver.anchor(for: firstBodyUtterance, in: ordered))
        #expect(!uttAnchor.textQuote.exact.isEmpty)

        // In-paper search on R2Vul
        let searchIndex = PaperSearchIndex(paper: ordered)
        let sumHits = searchIndex.search(#"\sum"#)
        #expect(sumHits.contains { $0.blockID == eq2Block.id })

        let spokenHits = searchIndex.search("from i equals 1 to n")
        #expect(spokenHits.contains { $0.blockID == eq2Block.id })

        let cellHits = searchIndex.search("82.80")
        #expect(cellHits.contains {
            if case .tableCell = $0.source { return $0.blockID == table1Block.id }
            return false
        })

        // Markdown export
        let md = MarkdownExporter.export(paper: ordered, annotations: [
            Annotation(paperID: paper.id, anchor: uttAnchor, kind: .highlight(.yellow), note: "Intro claim"),
            Annotation(paperID: paper.id, anchor: eq2Anchor, kind: .highlight(.blue)),
            Annotation(paperID: paper.id, anchor: tblRowAnchor, kind: .highlight(.green))
        ])
        #expect(md.contains("R2Vul"))
        #expect(md.contains("Intro claim"))
        #expect(md.contains("$$"))
    }
}
