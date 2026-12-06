import ArxivImport
import Foundation
import PaperModel
import Testing
@testable import PaperQA

@Suite("PaperQA Tests")
struct PaperQATests {

    // MARK: - Fixtures

    private static func makeSamplePaper() -> Paper {
        let hAbs = Block(id: "h-abs", kind: .heading(level: 1, number: nil, text: "Abstract"), role: .abstract, pageIndex: 0)
        let pAbs = Block(
            id: "p-abs",
            kind: .paragraph([
                .text("We introduce "),
                .text("AlphaCode", style: .bold),
                .text(", a framework for automated vulnerability repair using supervised fine-tuning (SFT) and preference alignment.")
            ]),
            role: .abstract,
            pageIndex: 0
        )

        let hMethod = Block(id: "h-method", kind: .heading(level: 1, number: "3", text: "Methodology"), role: .body, pageIndex: 2)
        let pMethod1 = Block(
            id: "p-method-1",
            kind: .paragraph([
                .text("Our training pipeline consists of two stages. First, we apply "),
                .text("SFT"),
                .text(" on curated reasoning traces. Second, we optimize preferences with "),
                .crossRef(display: "Equation (3)", targetBlockID: "eq-3"),
                .text(" and evaluate on "),
                .crossRef(display: "Table 2", targetBlockID: "tbl-2"),
                .text(".")
            ]),
            role: .body,
            pageIndex: 2
        )
        let listSteps = Block(
            id: "list-steps",
            kind: .list(ordered: true, items: [
                [.text("Collect vulnerability patches from open-source repositories.")],
                [.text("Distill step-by-step rationales with a teacher model.")],
            ]),
            role: .body,
            pageIndex: 2
        )

        let hSub = Block(id: "h-4-1", kind: .heading(level: 2, number: "4.1", text: "Ablation Studies"), role: .body, pageIndex: 4)
        let pSub = Block(
            id: "p-4-1",
            kind: .paragraph([
                .text("In this ablation we remove preference optimization and observe a 6.4 point F1 drop across benchmarks, as illustrated in "),
                .crossRef(display: "Figure 1", targetBlockID: "fig-1"),
                .text(".")
            ]),
            role: .body,
            pageIndex: 4
        )

        let eq3 = Block(
            id: "eq-3",
            kind: .equation(Equation(
                latex: #"\mathcal{L} = -\frac{1}{n} \sum_{i=1}^{n} \log P(y_i \mid x_i)"#,
                number: "(3)"
            )),
            role: .body,
            pageIndex: 3
        )

        let tbl1 = Block(
            id: "tbl-1",
            kind: .table(Table(
                label: "Table 1",
                caption: [.text("Dataset statistics across programming languages.")],
                rows: [
                    [TableCell(content: [.text("Language")], isHeader: true), TableCell(content: [.text("Samples")], isHeader: true)],
                    [TableCell(content: [.text("Python")]), TableCell(content: [.text("4,200")])],
                ],
                headerRowCount: 1
            )),
            role: .body,
            pageIndex: 3
        )

        let tbl2 = Block(
            id: "tbl-2",
            kind: .table(Table(
                label: "Table 2",
                caption: [.text("Comparison against baseline models on PrimeVul.")],
                rows: [
                    [TableCell(content: [.text("Model")], isHeader: true), TableCell(content: [.text("Macro-F1")], isHeader: true)],
                    [TableCell(content: [.text("Baseline")]), TableCell(content: [.text("71.2")])],
                    [TableCell(content: [.text("AlphaCode")]), TableCell(content: [.text("83.5")])],
                ],
                headerRowCount: 1
            )),
            role: .body,
            pageIndex: 3
        )

        let fig1 = Block(
            id: "fig-1",
            kind: .figure(Figure(
                label: "Figure 1",
                caption: [.text("Training reward trajectory over 5 epochs.")],
                imagePaths: ["img/fig1.png"]
            )),
            role: .body,
            pageIndex: 4
        )

        let hData = Block(id: "h-data", kind: .heading(level: 1, number: "5", text: "Benchmark Datasets"), role: .body, pageIndex: 5)
        let pData = Block(
            id: "p-data",
            kind: .paragraph([
                .text("We evaluate on MegaVul and BigVul benchmarks covering C and Java security flaws.")
            ]),
            role: .body,
            pageIndex: 5
        )

        let hRefs = Block(id: "h-refs", kind: .heading(level: 1, number: nil, text: "References"), role: .references, pageIndex: 8)
        let ref1 = Block(
            id: "ref-1",
            kind: .reference(label: "[1]", content: [.text("Smith et al., Quantum Cryptography in Paris, 2022.")]),
            role: .references,
            pageIndex: 8
        )

        return Paper(
            title: "AlphaCode: Automated Vulnerability Repair",
            authors: ["Alice Researcher", "Bob Engineer"],
            source: .arxivHTML,
            blocks: [hAbs, pAbs, hMethod, pMethod1, listSteps, eq3, tbl1, tbl2, hSub, pSub, fig1, hData, pData, hRefs, ref1]
        )
    }

    // MARK: - PaperChunker Tests

    @Test("Chunker preserves section boundaries, reading order, tables, equations, figures, lists, and skips references by default")
    func chunkerStructureAndContent() {
        let paper = Self.makeSamplePaper()
        let chunker = PaperChunker(targetMinChars: 500, targetMaxChars: 900)
        let chunks = chunker.chunk(paper: paper)

        #expect(!chunks.isEmpty)
        let joinedAll = chunks.map(\.text).joined(separator: "\n")

        // References skipped by default
        #expect(!joinedAll.contains("Quantum Cryptography"))

        // Table rendered with caption + header: value
        #expect(joinedAll.contains("Table 2: Comparison against baseline models on PrimeVul."))
        #expect(joinedAll.contains("Model: AlphaCode | Macro-F1: 83.5"))

        // Equation includes LaTeX and verbalized form
        #expect(joinedAll.contains("Equation (3):"))
        #expect(joinedAll.contains("In words:"))

        // Figure caption and list items included
        #expect(joinedAll.contains("Figure 1: Training reward trajectory over 5 epochs."))
        #expect(joinedAll.contains("1. Collect vulnerability patches"))

        // Section path & page index preserved
        let subChunk = chunks.first { $0.blockIDs.contains("p-4-1") }
        #expect(subChunk?.sectionHeadingPath == ["3 Methodology", "4.1 Ablation Studies"])
        #expect(subChunk?.pageIndex == 4)

        // Include references when flag is true
        let withRefs = PaperChunker(includeReferences: true).chunk(paper: paper)
        #expect(withRefs.map(\.text).joined(separator: "\n").contains("Quantum Cryptography"))
    }

    @Test("Chunker packs and splits long sections into ~500-900 character chunks")
    func chunkerRespectsTargetSizeRange() {
        var blocks: [Block] = [
            Block(id: "h1", kind: .heading(level: 1, number: "1", text: "Long Section"), role: .body, pageIndex: 0)
        ]
        for i in 0..<10 {
            let sentence = "Paragraph \(i) discusses detailed empirical findings on vulnerability detection pipelines across multiple languages and models. "
            blocks.append(Block(
                id: "p\(i)",
                kind: .paragraph([.text(String(repeating: sentence, count: 2))]),
                role: .body,
                pageIndex: i / 3
            ))
        }
        let paper = Paper(title: "Size Test", source: .arxivHTML, blocks: blocks)
        let chunks = PaperChunker(targetMinChars: 500, targetMaxChars: 900).chunk(paper: paper)

        #expect(chunks.count >= 3)
        for chunk in chunks.dropLast() {
            #expect(chunk.text.count >= 400)
            #expect(chunk.text.count <= 950)
        }
    }

    // MARK: - Retriever Tests

    @Test("Retriever ranks BM25 matches, expands abbreviations both ways, boosts section titles, and handles explicit references")
    func retrieverRankingAndExpansion() {
        let paper = Self.makeSamplePaper()
        let retriever = Retriever(paper: paper)

        // Explicit references put target block's chunk first
        let tableResults = retriever.retrieve(query: "What does Table 2 show?")
        #expect(tableResults.first?.matchedExplicitReference == true)
        #expect(tableResults.first?.chunk.blockIDs.contains("tbl-2") == true)

        let eqResults = retriever.retrieve(query: "Explain Equation 3")
        #expect(eqResults.first?.matchedExplicitReference == true)
        #expect(eqResults.first?.chunk.blockIDs.contains("eq-3") == true)

        let secResults = retriever.retrieve(query: "Summarize Section 4.1")
        #expect(secResults.first?.matchedExplicitReference == true)
        #expect(secResults.first?.chunk.blockIDs.contains("p-4-1") == true)

        let figResults = retriever.retrieve(query: "What is shown in Figure 1?")
        #expect(figResults.first?.matchedExplicitReference == true)
        #expect(figResults.first?.chunk.blockIDs.contains("fig-1") == true)

        // Bidirectional abbreviation expansion:
        // Long form -> short form ("SFT" appears in Methodology chunk p-method-1)
        let longToShort = retriever.retrieve(query: "How is supervised fine-tuning used?")
        #expect(longToShort.contains { $0.chunk.blockIDs.contains("p-method-1") })

        // Short form -> long form ("SFT" expands to "supervised fine-tuning" in Abstract)
        let shortToLong = retriever.retrieve(query: "What does SFT do in the abstract?")
        #expect(shortToLong.contains { $0.chunk.blockIDs.contains("p-abs") })

        // Section-title boost: "Benchmark" / "Datasets" matches section 5 heading
        let dataResults = retriever.retrieve(query: "What benchmarks are evaluated?")
        #expect(dataResults.first?.chunk.blockIDs.contains("p-data") == true)

        // Pinned block always comes first
        let pinned = retriever.retrieve(query: "Tell me more", pinnedBlockID: "fig-1")
        #expect(pinned.first?.chunk.blockIDs.contains("fig-1") == true)

        // Out-of-scope query returns no matches
        let unrelated = retriever.retrieve(query: "What is the capital of France?")
        #expect(unrelated.isEmpty)
    }

    // MARK: - PromptBuilder & CitationParser Tests

    @Test("PromptBuilder trims excerpts to character budget and formats compact history")
    func promptBuilderBudgetTrimming() {
        let longText = String(repeating: "Detailed experimental result on vulnerability detection. ", count: 16)
        let results = (0..<6).map { idx in
            RetrievalResult(
                chunk: PaperChunk(
                    id: "c\(idx)",
                    text: longText,
                    blockIDs: ["b\(idx)"],
                    primaryBlockID: "b\(idx)",
                    sectionHeadingPath: ["Section \(idx + 1)"],
                    pageIndex: idx
                ),
                score: Double(10 - idx)
            )
        }
        let history = [
            QAHistoryTurn(question: "Q1?", answer: String(repeating: "Long answer one. ", count: 30)),
            QAHistoryTurn(question: "Q2?", answer: "Short answer two."),
            QAHistoryTurn(question: "Q3?", answer: "Recent answer three."),
        ]

        let builder = PromptBuilder(maxContextCharacters: 2_200, maxExcerpts: 6, maxHistoryExchanges: 2, maxHistoryCharacters: 500)
        let built = builder.build(
            paperTitle: "Test Paper",
            authors: ["Alice", "Bob"],
            question: "What are the results?",
            results: results,
            history: history
        )

        #expect(built.prompt.count <= 2_350)
        #expect(built.citations.count >= 1)
        #expect(built.citations.count < 6)
        #expect(!built.prompt.contains("Q1?"))
        #expect(built.prompt.contains("Q2?"))
        #expect(built.prompt.contains("Q3?"))
        #expect(built.prompt.contains("[1]"))
    }

    @Test("CitationParser maps valid bracket citations to block IDs and strips them for speech")
    func citationParserMappingAndSpeech() {
        let sources = [
            CitationSource(
                index: 1,
                chunkID: "c0",
                blockIDs: ["h1", "p1"],
                primaryBlockID: "p1",
                sectionHeadingPath: ["Introduction"],
                pageIndex: 0,
                excerpt: "Excerpt one"
            ),
            CitationSource(
                index: 2,
                chunkID: "c1",
                blockIDs: ["eq-2"],
                primaryBlockID: "eq-2",
                sectionHeadingPath: ["Method"],
                pageIndex: 2,
                excerpt: "Excerpt two"
            ),
        ]

        let answer = "R2Vul uses RLAIF [1] and optimizes Equation 2 [1, 2] as shown in 2024 [2024]."
        let extracted = CitationParser.extractCitations(from: answer, sources: sources)
        #expect(extracted.map(\.index) == [1, 2])
        #expect(extracted[0].primaryBlockID == "p1")
        #expect(extracted[1].blockIDs == ["eq-2"])

        let segments = CitationParser.parseSegments(in: answer, sources: sources)
        let citationNumbers = segments.compactMap { seg -> Int? in
            if case .citation(let n, _) = seg { return n }
            return nil
        }
        #expect(citationNumbers == [1, 1, 2])

        let spoken = CitationParser.stripCitationsForSpeech(answer, sourceCount: sources.count)
        #expect(!spoken.contains("[1]"))
        #expect(!spoken.contains("[1, 2]"))
        #expect(spoken.contains("[2024]"))
        #expect(spoken == "R2Vul uses RLAIF and optimizes Equation 2 as shown in 2024 [2024].")
    }

    // MARK: - Real arXiv Fixture Retrieval Test

    @Test("Real arXiv fixture (2504.04699 R2Vul) retrieves dataset, SFT comparison, and Equation 2 accurately")
    func realArxivFixtureRetrieval() throws {
        let testsRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureURL = testsRoot.appendingPathComponent("ArxivImportTests/Fixtures/2504.04699.html")
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            return
        }

        let html = try String(contentsOf: fixtureURL, encoding: .utf8)
        let baseURL = URL(string: "https://arxiv.org/html/2504.04699")!
        let paper = try ArxivImporter.parse(html: html, baseURL: baseURL, arxivID: "2504.04699")

        let retriever = Retriever(paper: paper)
        #expect(!retriever.chunks.isEmpty)

        // Dataset question should retrieve chunks mentioning datasets / benchmarks
        let datasetResults = retriever.retrieve(query: "What dataset do they build?", topK: 5)
        #expect(!datasetResults.isEmpty)
        let datasetText = datasetResults.map(\.chunk.text).joined(separator: "\n").lowercased()
        #expect(datasetText.contains("dataset"))

        // SFT comparison
        let sftResults = retriever.retrieve(query: "How does R2Vul compare with SFT?", topK: 5)
        #expect(!sftResults.isEmpty)
        let sftText = sftResults.map(\.chunk.text).joined(separator: "\n")
        #expect(sftText.contains("SFT") || sftText.lowercased().contains("supervised fine-tuning"))

        // Explicit Equation 2
        let eq2Results = retriever.retrieve(query: "Explain equation 2", topK: 3)
        #expect(eq2Results.first?.matchedExplicitReference == true)
        #expect(eq2Results.first?.chunk.explicitTargetKeys.contains("equation:2") == true)
    }
}
