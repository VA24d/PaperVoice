import Foundation
import PaperModel
import Testing
@testable import SpeechScript

// MARK: - Helpers

private func extractSubstring(in inlines: [Inline], start: TextPosition, end: TextPosition) -> String {
    var result = ""
    for idx in start.inline...end.inline {
        let chars = Array(inlines[idx].displayText)
        let lo = (idx == start.inline) ? start.offset : 0
        let hi = (idx == end.inline) ? end.offset : chars.count
        result += String(chars[lo..<hi])
    }
    return result
}

private struct StubMathVerbalizer: MathVerbalizer {
    let response: String?
    func verbalize(latex: String, context: String) async -> String? {
        response
    }
}

private actor SpyMathVerbalizer: MathVerbalizer {
    private(set) var calls: [(latex: String, context: String)] = []
    let response: String?

    init(response: String?) {
        self.response = response
    }

    func verbalize(latex: String, context: String) async -> String? {
        calls.append((latex, context))
        return response
    }

    func callCount() -> Int { calls.count }
    func lastCall() -> (latex: String, context: String)? { calls.last }
}

private actor SpyTableSummarizer: TableSummarizer {
    private(set) var calls: [(table: Table, context: String)] = []
    let response: String?

    init(response: String?) {
        self.response = response
    }

    func summarize(table: Table, context: String) async -> String? {
        calls.append((table, context))
        return response
    }

    func callCount() -> Int { calls.count }
    func lastCall() -> (table: Table, context: String)? { calls.last }
}

// MARK: - LatexSpeech Tests

@Suite("LatexSpeech")
struct LatexSpeechTests {
    private let forbiddenChars = CharacterSet(charactersIn: #"\{}_^"#)

    @Test("R2Vul Equation 1: ORPO total loss")
    func r2vulEquation1() {
        let latex = #"\mathcal{L}_{\text{ORPO}}=\mathcal{L}_{\text{SFT}}(x,r^{+};\theta)+\lambda\,\mathcal{L}_{\text{OR}}(x,r^{+},r^{-};\theta)"#
        let spoken = LatexSpeech.verbalize(latex)

        #expect(spoken.rangeOfCharacter(from: forbiddenChars) == nil)
        #expect(spoken.contains("L sub ORPO"))
        #expect(spoken.contains("equals"))
        #expect(spoken.contains("L sub SFT"))
        #expect(spoken.contains("r plus"))
        #expect(spoken.contains("theta"))
        #expect(spoken.contains("plus lambda"))
        #expect(spoken.contains("L sub OR"))
        #expect(spoken.contains("r minus"))
    }

    @Test("R2Vul Equation 2: SFT loss")
    func r2vulEquation2() {
        let latex = #"\mathcal{L}_{\text{SFT}}=-\frac{1}{n}\sum_{i=1}^{n}\log P(r_{i}^{+}\mid x_{i};\theta)"#
        let spoken = LatexSpeech.verbalize(latex)

        #expect(spoken.rangeOfCharacter(from: forbiddenChars) == nil)
        #expect(spoken.contains("L sub SFT"))
        #expect(spoken.contains("equals"))
        #expect(spoken.contains("minus 1 over n"))
        #expect(spoken.contains("the sum from i equals 1 to n of"))
        #expect(spoken.contains("log P"))
        #expect(spoken.contains("r sub i plus"))
        #expect(spoken.contains("given"))
        #expect(spoken.contains("x sub i"))
        #expect(spoken.contains("theta"))
    }

    @Test("R2Vul Equation 3: OR loss")
    func r2vulEquation3() {
        let latex = #"\mathcal{L}_{\text{OR}}=-\frac{1}{n}\sum_{i=1}^{n}\log\sigma\left(\log\frac{\text{odds}_{\theta}(r_{i}^{+}\mid x_{i})}{\text{odds}_{\theta}(r_{i}^{-}\mid x_{i})}\right)"#
        let spoken = LatexSpeech.verbalize(latex)

        #expect(spoken.rangeOfCharacter(from: forbiddenChars) == nil)
        #expect(spoken.contains("L sub OR"))
        #expect(spoken.contains("minus 1 over n"))
        #expect(spoken.contains("the sum from i equals 1 to n of"))
        #expect(spoken.contains("log sigma"))
        #expect(spoken.contains("the fraction"))
        #expect(spoken.contains("odds sub theta"))
        #expect(spoken.contains("r sub i plus"))
        #expect(spoken.contains("r sub i minus"))
        #expect(spoken.contains("given"))
        #expect(spoken.contains("over"))
    }

    @Test("Fractions, scripts, norms, accents, relations, matrices, unknown commands")
    func commonLatexConstructs() {
        let simpleFrac = LatexSpeech.verbalize(#"\frac{a}{b}"#)
        #expect(simpleFrac == "a over b")

        let complexFrac = LatexSpeech.verbalize(#"\frac{x + 1}{y - 2}"#)
        #expect(complexFrac == "the fraction x plus 1 over y minus 2")

        #expect(LatexSpeech.verbalize("x^{2} + y^{3} + z^{n}") == "x squared plus y cubed plus z to the power n")
        #expect(LatexSpeech.verbalize(#"\prod_{k=1}^{m} \exp(x_k)"#).contains("the product from k equals 1 to m of exp of x sub k"))
        #expect(LatexSpeech.verbalize(#"r^{+} \succ r^{-}"#) == "r plus is preferred over r minus")
        #expect(LatexSpeech.verbalize(#"\| w \|_{2}"#) == "the norm of w sub 2")
        #expect(LatexSpeech.verbalize(#"\hat{y} + \bar{x} + \tilde{z}"#) == "y hat plus x bar plus z tilde")
        #expect(LatexSpeech.verbalize(#"\mathbb{E}_{x \sim D}[f(x)]"#) == "expected value over x distributed as D of f of x")
        #expect(LatexSpeech.verbalize(#"a \cdot b \times c \leq d"#) == "a times b times c less than or equal to d")
        #expect(LatexSpeech.verbalize(#"A = \begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#) == "A equals a matrix")

        let unknown = LatexSpeech.verbalize(#"\unknowncmd x \anothercmd{y}"#)
        #expect(unknown.rangeOfCharacter(from: forbiddenChars) == nil)
        #expect(unknown == "x y")
    }
}

// MARK: - TextNormalizer Tests

@Suite("TextNormalizer")
struct TextNormalizerTests {

    @Test("Abbreviations, numbers, symbols, acronyms, URLs")
    func normalizationRules() {
        #expect(TextNormalizer.normalize("e.g., i.e., vs., w.r.t., resp.") == "for example, that is, versus, with respect to, respectively")
        #expect(TextNormalizer.normalize("Smith et al. showed") == "Smith and colleagues showed")
        #expect(TextNormalizer.normalize("Fig. 1, Figs. 2–3, Eq. (4), Eqs. 5–6, Sec. 3.2, Tab. 1") ==
                "Figure 1, Figures 2 to 3, Equation 4, Equations 5 to 6, Section 3.2, Table 1")
        #expect(TextNormalizer.normalize("82.80%") == "82.8 percent")
        #expect(TextNormalizer.normalize("p < 0.05") == "p less than 0.05")
        #expect(TextNormalizer.normalize("10k replicas and 1.5B params") == "10 thousand replicas and 1.5 billion params")
        #expect(TextNormalizer.normalize("2 × 3 in 3–5 runs") == "2 times 3 in 3 to 5 runs")
        #expect(TextNormalizer.normalize("C# and F1 score") == "C sharp and F 1 score")

        let acronyms = TextNormalizer.normalize("LLM uses SAST at NASA")
        #expect(acronyms.contains("L L M"))
        #expect(!acronyms.contains("S A S T"))
        #expect(!acronyms.contains("N A S A"))
        #expect(acronyms.lowercased().contains("sast"))
        #expect(acronyms.lowercased().contains("nasa"))

        #expect(TextNormalizer.normalize("See https://arxiv.org/abs/2504.04699.") == "See link.")
        #expect(TextNormalizer.normalize("a ≤ b ≥ c ≈ d → e ∈ S ± 1") ==
                "a less than or equal to b greater than or equal to c approximately d to e in S plus or minus 1")
    }
}

// MARK: - SpeechScriptBuilder Tests

@Suite("SpeechScriptBuilder")
struct SpeechScriptBuilderTests {

    @Test("Sentence splitter does not split after et al., abbreviations, decimals, or initials")
    func sentenceSplitRepair() async {
        let text = "Hong et al. 2024 showed e.g. that Fig. 1 and Eq. (3) hold at p < 0.05 for J. R. Smith vs. baseline in Sec. 3.2. Next sentence."
        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [Block(id: "b1", kind: .paragraph([.text(text)]), role: .body)]
        )
        let utterances = await SpeechScriptBuilder(settings: SpeechSettings()).build(paper: paper)

        #expect(utterances.count == 2)
        #expect(utterances[0].spokenText.contains("Hong and colleagues 2024 showed"))
        #expect(utterances[0].spokenText.contains("Section 3.2."))
        #expect(utterances[1].spokenText == "Next sentence.")
    }

    @Test("Citation removal cleans leftover parentheses and spacing")
    func citationCleanup() async {
        let inlines: [Inline] = [
            .text("Recent work ("),
            .citation(display: "Smith et al., 2021", keys: ["smith21"]),
            .text(") outperforms baselines "),
            .citation(display: "[12]", keys: ["12"]),
            .text(" on C#."),
        ]
        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [Block(id: "p1", kind: .paragraph(inlines), role: .body)]
        )

        let skipped = await SpeechScriptBuilder(settings: SpeechSettings()).build(paper: paper)
        #expect(skipped.count == 1)
        #expect(skipped[0].spokenText == "Recent work outperforms baselines on C sharp.")

        var keepSettings = SpeechSettings()
        keepSettings.skipCitations = false
        let kept = await SpeechScriptBuilder(settings: keepSettings).build(paper: paper)
        #expect(kept.count == 1)
        #expect(kept[0].spokenText.contains("citation"))
    }

    @Test("Highlight round-trip: displayText substring between start/end equals original sentence")
    func highlightRoundTrip() async {
        let inlines: [Inline] = [
            .text("As shown in "),
            .crossRef(display: "Table 1", targetBlockID: "t1"),
            .text(", "),
            .math(latex: "p < 0.05", fallbackText: "p < 0.05"),
            .text(" holds "),
            .citation(display: "[4]", keys: ["4"]),
            .text(". Second sentence mentions "),
            .link(text: "our repo", url: "https://example.com"),
            .text("."),
        ]
        let listItems: [[Inline]] = [
            [.text("First item."), .text(" Extra detail.")],
            [.text("Second item with "), .math(latex: "x_i", fallbackText: "xᵢ"), .text(".")],
        ]
        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [
                Block(id: "p1", kind: .paragraph(inlines), role: .body),
                Block(id: "l1", kind: .list(ordered: true, items: listItems), role: .body),
            ]
        )

        let utterances = await SpeechScriptBuilder(settings: SpeechSettings()).build(paper: paper)
        #expect(utterances.count == 5)

        let p0 = utterances[0]
        #expect(extractSubstring(in: inlines, start: p0.start!, end: p0.end!) == "As shown in Table 1, p < 0.05 holds [4].")
        let p1 = utterances[1]
        #expect(extractSubstring(in: inlines, start: p1.start!, end: p1.end!) == "Second sentence mentions our repo.")

        let l0 = utterances[2]
        #expect(l0.start?.item == 0)
        #expect(l0.spokenText.hasPrefix("1. "))
        #expect(extractSubstring(in: listItems[0], start: l0.start!, end: l0.end!) == "First item.")

        let l1 = utterances[3]
        #expect(l1.start?.item == 0)
        #expect(extractSubstring(in: listItems[0], start: l1.start!, end: l1.end!) == "Extra detail.")

        let l2 = utterances[4]
        #expect(l2.start?.item == 1)
        #expect(l2.spokenText.contains("x sub i"))
        #expect(extractSubstring(in: listItems[1], start: l2.start!, end: l2.end!) == "Second item with xᵢ.")
    }

    @Test("Long sentences (> 300 chars) split into chunks <= 300 chars")
    func longSentenceChunking() async {
        let longText = "First we collect a large multi-language vulnerability dataset across five languages; second we prompt a teacher model to generate structured reasoning chains, and third we distill the student model using odds ratio preference optimization, which substantially outperforms supervised fine-tuning across all evaluated benchmarks."
        #expect(longText.count > 300)

        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [Block(id: "p1", kind: .paragraph([.text(longText)]), role: .body)]
        )
        let utterances = await SpeechScriptBuilder(settings: SpeechSettings()).build(paper: paper)

        #expect(utterances.count >= 2)
        for u in utterances {
            #expect(u.spokenText.count <= 300)
            #expect(u.start != nil && u.end != nil)
        }
        let reassembled = utterances.map { extractSubstring(in: [.text(longText)], start: $0.start!, end: $0.end!) }.joined(separator: " ")
        #expect(reassembled == longText)
    }

    @Test("Synthetic R2Vul Table 1: captionOnly vs rowByRow with multi-row headers and dash skipping")
    func r2vulTableReading() async {
        let table = Table(
            label: "Table 1",
            caption: [.math(latex: "F_1", fallbackText: "F1"), .text(" scores (%) for five programming languages.")],
            rows: [
                // Multi-row header: row 0 & row 1
                [
                    TableCell(content: [.text("Model")], isHeader: true, colSpan: 1, rowSpan: 2),
                    TableCell(content: [.text("Language")], isHeader: true, colSpan: 3, rowSpan: 1),
                    TableCell(content: [.text("Macro-F1")], isHeader: true, colSpan: 1, rowSpan: 2),
                ],
                [
                    TableCell(content: [.text("C#")], isHeader: true),
                    TableCell(content: [.text("Java")], isHeader: true),
                    TableCell(content: [.text("Python")], isHeader: true),
                ],
                // Group subheader row
                [
                    TableCell(content: [.text("SAST")], colSpan: 5),
                ],
                // Body row with dashes
                [
                    TableCell(content: [.text("Semgrep")]),
                    TableCell(content: [.text("0.0")]),
                    TableCell(content: [.text("3.92")]),
                    TableCell(content: [.text("–")]),
                    TableCell(content: [.text("5.90")]),
                ],
                // Body row with all scores
                [
                    TableCell(content: [.text("R2Vul-1.5B")]),
                    TableCell(content: [.text("88.89")]),
                    TableCell(content: [.math(latex: #"\mathbf{86.13}^{\dagger}"#, fallbackText: "86.13†")]),
                    TableCell(content: [.text("79.64")]),
                    TableCell(content: [.text("81.03")]),
                ],
            ],
            headerRowCount: 2
        )
        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [Block(id: "t1", kind: .table(table), role: .body)]
        )

        var captionSettings = SpeechSettings()
        captionSettings.tableMode = .captionOnly
        let captionOnly = await SpeechScriptBuilder(settings: captionSettings).build(paper: paper)
        #expect(captionOnly.count == 1)
        #expect(captionOnly[0].spokenText.hasPrefix("Table 1:"))
        #expect(captionOnly[0].start?.row == nil)

        var rowSettings = SpeechSettings()
        rowSettings.tableMode = .rowByRow
        let rowByRow = await SpeechScriptBuilder(settings: rowSettings).build(paper: paper)

        #expect(rowByRow.count == 4)
        #expect(rowByRow[0].start?.row == nil)
        #expect(rowByRow[1].start?.row == 2)
        #expect(rowByRow[1].spokenText.lowercased() == "sast.")
        #expect(rowByRow[2].start?.row == 3)
        #expect(rowByRow[2].spokenText == "Semgrep: Language C sharp 0.0, Language Java 3.92, Macro F 1: 5.90.")
        #expect(!rowByRow[2].spokenText.contains("Python"))
        #expect(rowByRow[3].start?.row == 4)
        #expect(rowByRow[3].spokenText.contains("Language Java 86.13"))
        #expect(!rowByRow[3].spokenText.contains("dagger"))
    }

    @Test("Role skipping, headings, equations, figures, code, footnotes, and sequential IDs")
    func rolesAndSpecialBlocks() async {
        let paper = Paper(
            title: "R2Vul: Reasoning Distillation",
            authors: ["Alice", "Bob", "Carol", "Dave"],
            source: .arxivHTML,
            blocks: [
                Block(id: "front0", kind: .paragraph([.text("University Affiliation, alice@example.edu")]), role: .front),
                Block(id: "abs1", kind: .paragraph([.text("Abstract text"), .footnoteRef(footnoteID: "fn1", mark: "1"), .text(".")]), role: .abstract),
                Block(id: "h1", kind: .heading(level: 2, number: "3.2", text: "Reasoning Distillation with RLAIF"), role: .body),
                Block(id: "eq1", kind: .equation(Equation(latex: "x = 1", number: "(1)")), role: .body),
                Block(id: "eq2", kind: .equation(Equation(latex: nil, number: "(2)", rawText: "y = a + b")), role: .body),
                Block(id: "eq3", kind: .equation(Equation(latex: nil, number: "(3)", rawText: "\u{FFFD}\u{E001}")), role: .body),
                Block(id: "fig1", kind: .figure(Figure(label: "Figure 1", caption: [.text("Overview of R2Vul.")])), role: .body),
                Block(id: "code1", kind: .code(caption: nil, text: "let x = 1"), role: .body),
                Block(id: "ack1", kind: .paragraph([.text("We thank the reviewers.")]), role: .acknowledgements),
                Block(id: "ref1", kind: .reference(label: "[1]", content: [.text("Author. Paper. 2024.")]), role: .references),
                Block(id: "app1", kind: .paragraph([.text("Extra prompts.")]), role: .appendix),
            ],
            footnotes: [
                Footnote(id: "fn1", mark: "1", content: [.text("Code is open source.")]),
            ]
        )

        let defaultSettings = SpeechSettings()
        let defaultScript = await SpeechScriptBuilder(settings: defaultSettings).build(paper: paper)

        // IDs strictly sequential 0..<count
        for (idx, u) in defaultScript.enumerated() {
            #expect(u.id == idx)
        }

        // Front matter brief: title + "By Alice and colleagues.", raw affiliation skipped
        #expect(defaultScript[0].spokenText == "R 2 Vul: Reasoning Distillation.")
        #expect(defaultScript[1].spokenText == "By Alice and colleagues.")
        #expect(!defaultScript.contains { $0.spokenText.contains("University Affiliation") })

        // Roles skipped by default
        #expect(!defaultScript.contains { $0.blockID == "ack1" || $0.blockID == "ref1" || $0.blockID == "app1" })

        // Heading format + longer pauseAfter than body
        let heading = defaultScript.first { $0.blockID == "h1" }!
        #expect(heading.kind == .heading)
        #expect(heading.spokenText == "Section 3.2. Reasoning Distillation with R L A I F.")
        #expect(heading.pauseAfter >= 0.45)

        // Equation utterances
        let eq1 = defaultScript.first { $0.blockID == "eq1" }!
        #expect(eq1.spokenText == "Equation 1: x equals 1")
        let eq2 = defaultScript.first { $0.blockID == "eq2" }!
        #expect(eq2.spokenText == "Equation 2: y equals a plus b")
        let eq3 = defaultScript.first { $0.blockID == "eq3" }!
        #expect(eq3.spokenText.hasPrefix("Equation 3: shown on screen"), "got: \(eq3.spokenText)")

        // Figure caption + Code listing
        #expect(defaultScript.first { $0.blockID == "fig1" }?.spokenText == "Figure 1: Overview of R 2 Vul.")
        #expect(defaultScript.first { $0.blockID == "code1" }?.spokenText == "Code listing")

        // Footnotes off by default
        #expect(!defaultScript.contains { $0.kind == .footnote })

        // Optional verbalizer overrides display equation, and toggles turn on footnotes/references/appendix/acknowledgements
        var allOn = SpeechSettings()
        allOn.readFootnotes = true
        allOn.readReferences = true
        allOn.readAppendix = true
        allOn.readAcknowledgements = true
        allOn.readCode = true

        let customScript = await SpeechScriptBuilder(
            settings: allOn,
            verbalizer: StubMathVerbalizer(response: "x is set to one")
        ).build(paper: paper)

        #expect(customScript.first { $0.blockID == "eq1" }?.spokenText == "Equation 1: x is set to one")
        #expect(customScript.contains { $0.kind == .footnote && $0.spokenText.contains("Code is open source") })
        #expect(customScript.contains { $0.blockID == "ack1" })
        #expect(customScript.contains { $0.blockID == "ref1" })
        #expect(customScript.contains { $0.blockID == "app1" })
        #expect(customScript.first { $0.blockID == "code1" }?.spokenText == "let x = 1")
    }
}

// MARK: - Review fixes

@Suite("Review fixes")
struct ReviewFixTests {
    @Test("Superscript footnote marks are silent, superscript math-like text is kept")
    func superscriptFootnoteMarks() async {
        let cell: [Inline] = [.text("Qwen2.5-0.5B / "), .text("R2Vul", style: .smallCaps), .text("1", style: .superscript)]
        let paper = Paper(title: "T", source: .arxivHTML, blocks: [Block(id: "b0", kind: .paragraph(cell + [.text(" wins.")]))])
        let script = await SpeechScriptBuilder(settings: SpeechSettings()).build(paper: paper)
        let body = script.first { $0.blockID == "b0" }?.spokenText ?? ""
        #expect(body.contains("R 2 Vul wins"))
        #expect(!body.contains("R2Vul1"))
        #expect(isFootnoteMark("†"))
        #expect(isFootnoteMark("1,2"))
        #expect(!isFootnoteMark("th"))
    }

    @Test("snake_case identifiers are read as words")
    func snakeCase() {
        #expect(TextNormalizer.normalize("the item_num field").contains("item num"))
        #expect(TextNormalizer.normalize("avio_read").contains("avio read"))
    }
}

@Suite("Model name normalization")
struct ModelNameTests {
    @Test("Model names with versions and sizes read naturally")
    func modelNames() {
        let q = TextNormalizer.normalize("Qwen2.5-0.5B / R2Vul")
        #expect(q.contains("Qwen 2.5, 0.5 billion"), "got: \(q)")
        #expect(q.contains("R 2 Vul"), "got: \(q)")
        #expect(TextNormalizer.normalize("Desc2Fix works").contains("Desc 2 Fix"))
        #expect(TextNormalizer.normalize("results 3–5 hold").contains("3 to 5"))
        #expect(TextNormalizer.normalize("F1 score").contains("F 1"))
    }
}

@Suite("Narration modes")
struct NarrationModeTests {
    @Test("Formula .explain uses verbalizer with surrounding context; .literal ignores it; inline stays literal")
    func formulaExplainVsLiteral() async {
        let latex = #"\mathcal{L}_{\text{SFT}}=-\frac{1}{n}\sum_{i=1}^{n}\log P(r_{i}^{+}\mid x_{i};\theta)"#
        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [
                Block(id: "p1", kind: .paragraph([.text("We first train with supervised fine-tuning using "), .math(latex: "r_i^+", fallbackText: "rᵢ⁺"), .text(".")])),
                Block(id: "eq2", kind: .equation(Equation(latex: latex, number: "(2)"))),
                Block(id: "p2", kind: .paragraph([.text("Here n is the number of valid reasoning chains.")])),
            ]
        )

        let explanation = "The SFT loss averages the negative log-probability of the valid reasoning over the n samples."
        let explainSpy = SpyMathVerbalizer(response: explanation)
        var explainSettings = SpeechSettings()
        explainSettings.formulaMode = .explain

        let explained = await SpeechScriptBuilder(settings: explainSettings, verbalizer: explainSpy).build(paper: paper)
        #expect(await explainSpy.callCount() == 1) // inline r_i^+ did NOT call verbalizer
        let call = await explainSpy.lastCall()
        #expect(call?.latex == latex)
        #expect(call?.context.contains("supervised fine-tuning") == true)
        #expect(call?.context.contains("number of valid reasoning chains") == true)

        let p1Utterance = explained.first { $0.blockID == "p1" }!
        #expect(p1Utterance.spokenText.contains("r sub i plus"))

        let eqUtterance = explained.first { $0.blockID == "eq2" }!
        #expect(eqUtterance.spokenText == "Equation 2: \(explanation)")

        // .literal never calls verbalizer and reads literal rules
        let literalSpy = SpyMathVerbalizer(response: explanation)
        var literalSettings = SpeechSettings()
        literalSettings.formulaMode = .literal

        let literal = await SpeechScriptBuilder(settings: literalSettings, verbalizer: literalSpy).build(paper: paper)
        #expect(await literalSpy.callCount() == 0)
        let literalEq = literal.first { $0.blockID == "eq2" }!
        #expect(literalEq.spokenText.hasPrefix("Equation 2: "))
        #expect(literalEq.spokenText.contains("minus 1 over n"))

        // nil verbalizer and nil return fall back to literal rules
        let nilVerbalizer = await SpeechScriptBuilder(settings: explainSettings, verbalizer: nil).build(paper: paper)
        #expect(nilVerbalizer.first { $0.blockID == "eq2" }?.spokenText == literalEq.spokenText)

        let nilResponse = await SpeechScriptBuilder(settings: explainSettings, verbalizer: SpyMathVerbalizer(response: nil)).build(paper: paper)
        #expect(nilResponse.first { $0.blockID == "eq2" }?.spokenText == literalEq.spokenText)
    }

    @Test("Table .summary places summary sentences after caption with nil highlight; nil falls back to captionOnly")
    func tableSummaryAndFallbacks() async {
        let table = Table(
            label: "Table 1",
            caption: [.text("Macro F1 scores (%) across models. "), .math(latex: #"\dagger"#, fallbackText: "†"), .text(" denotes significance.")],
            rows: [
                [TableCell(content: [.text("Model")], isHeader: true), TableCell(content: [.text("Macro-F1")], isHeader: true)],
                [TableCell(content: [.text("R2Vul-7B")]), TableCell(content: [.math(latex: #"81.5^{\dagger}"#, fallbackText: "81.5†")])],
            ],
            headerRowCount: 1
        )
        let paper = Paper(
            title: "",
            source: .arxivHTML,
            blocks: [
                Block(id: "p1", kind: .paragraph([.text("Table 1 compares vulnerability detection models.")])),
                Block(id: "t1", kind: .table(table)),
                Block(id: "p2", kind: .paragraph([.text("Larger models consistently improve macro F1.")])),
            ]
        )

        let summaryText = "R 2 Vul leads every size class, reaching 81.5 macro F 1 at 7 billion parameters. It beats the strongest baseline by over 6 points."
        let spy = SpyTableSummarizer(response: summaryText)
        var summarySettings = SpeechSettings()
        summarySettings.tableMode = .summary

        let script = await SpeechScriptBuilder(settings: summarySettings, tableSummarizer: spy).build(paper: paper)
        #expect(await spy.callCount() == 1)
        let call = await spy.lastCall()
        #expect(call?.context.contains("Table 1 compares") == true)
        #expect(call?.context.contains("Larger models") == true)

        let tableUtterances = script.filter { $0.blockID == "t1" }
        #expect(tableUtterances.count == 3)
        // Caption utterance has caption highlight (row == nil, inline != nil) and no "dagger"
        #expect(tableUtterances[0].spokenText.hasPrefix("Table 1:"))
        #expect(!tableUtterances[0].spokenText.contains("dagger"))
        #expect(tableUtterances[0].start?.row == nil)
        #expect(tableUtterances[0].start != nil)
        // Summary utterances highlight whole table block (start == nil && end == nil)
        #expect(tableUtterances[1].kind == .table)
        #expect(tableUtterances[1].start == nil && tableUtterances[1].end == nil)
        #expect(tableUtterances[1].spokenText == "R 2 Vul leads every size class, reaching 81.5 macro F 1 at 7 billion parameters.")
        #expect(tableUtterances[2].kind == .table)
        #expect(tableUtterances[2].start == nil && tableUtterances[2].end == nil)
        #expect(tableUtterances[2].spokenText == "It beats the strongest baseline by over 6 points.")

        // nil summarizer / nil response -> caption only
        let nilSummarizerScript = await SpeechScriptBuilder(settings: summarySettings, tableSummarizer: nil).build(paper: paper)
        #expect(nilSummarizerScript.filter { $0.blockID == "t1" }.count == 1)

        let nilResponseScript = await SpeechScriptBuilder(settings: summarySettings, tableSummarizer: SpyTableSummarizer(response: nil)).build(paper: paper)
        #expect(nilResponseScript.filter { $0.blockID == "t1" }.count == 1)

        // .captionOnly and .rowByRow ignore tableSummarizer
        let ignoredSpy = SpyTableSummarizer(response: summaryText)
        var captionSettings = SpeechSettings()
        captionSettings.tableMode = .captionOnly
        _ = await SpeechScriptBuilder(settings: captionSettings, tableSummarizer: ignoredSpy).build(paper: paper)
        #expect(await ignoredSpy.callCount() == 0)

        var rowSettings = SpeechSettings()
        rowSettings.tableMode = .rowByRow
        let rowScript = await SpeechScriptBuilder(settings: rowSettings, tableSummarizer: ignoredSpy).build(paper: paper)
        #expect(await ignoredSpy.callCount() == 0)
        #expect(rowScript.filter { $0.blockID == "t1" }.count == 2)
    }

    @Test("Kokoro-friendly cleanup strips daggers and section symbols")
    func kokoroSymbolCleanup() {
        #expect(TextNormalizer.normalize("See §3.2 and § 4 for details.") == "See Section 3.2 and Section 4 for details.")
        #expect(!TextNormalizer.normalize("Score 86.13† vs −1.5").contains("†"))
        #expect(TextNormalizer.normalize("Score 86.13† vs −1.5") == "Score 86.13 versus minus 1.5")
    }
}

@Suite("Listening fixes")
struct ListeningFixTests {
    @Test("Spaced slash becomes a pause, word slash a space")
    func slashes() {
        let s = TextNormalizer.normalize("Qwen2.5-0.5B / R2Vul and/or CLS")
        #expect(!s.contains("/"), "got: \(s)")
        #expect(s.contains("and or"), "got: \(s)")
    }
}

@Suite struct ReadingOrderTests {
    @Test func tableIsReadAfterTheParagraphThatMentionsIt() async {
        var settings = SpeechSettings()
        settings.tableMode = .captionOnly
        let table = Table(label: "Table 1", caption: [.text("Macro F1 per language.", style: [])],
                          rows: [[TableCell(content: [.text("A", style: [])])]], headerRowCount: 0)
        let paper = Paper(title: "T", source: .pdfOnDevice, blocks: [
            Block(id: "b0", kind: .heading(level: 1, number: "5", text: "Results")),
            Block(id: "b1", kind: .table(table)),
            Block(id: "b2", kind: .paragraph([.text("Our method wins, as Table 1 shows.", style: [])])),
            Block(id: "b3", kind: .heading(level: 1, number: "6", text: "Discussion")),
        ])
        let utterances = await SpeechScriptBuilder(settings: settings).build(paper: paper)
        let order = utterances.map(\.blockID).filter { $0 == "b1" || $0 == "b2" }
        #expect(order.first == "b2")
        #expect(order.last == "b1")
        #expect(paper.inReadingOrder().blocks.map(\.id) == ["b0", "b2", "b1", "b3"])
    }
}

@Suite struct AbbreviationTests {
    @Test func findsDefinitions() {
        let defs = Dictionary(uniqueKeysWithValues: AbbreviationExpander.definitions(in:
            "Vulnerability detection (VD) is core. Large Language Models (LLMs) and chain-of-thought (CoT) "
            + "help, as does Locality-Sensitive Hashing (LSH). Preference tuning (RLAIF) is not a definition. Recall (R)."))
        #expect(defs["VD"] == "vulnerability detection")
        #expect(defs["LLM"] == "large language model")
        #expect(defs["CoT"] == "chain-of-thought")
        #expect(defs["LSH"] == "locality-sensitive hashing")
        #expect(defs["RLAIF"] == nil)
        #expect(defs["R"] == nil)
    }

    @Test func expandsLaterUsesAndDropsDefinitionParenthetical() {
        let x = AbbreviationExpander(definitions: ["VD": "vulnerability detection", "LLM": "large language model",
                                                   "FPR": "false positive rate", "RQ": "research question"])
        #expect(x.apply("Vulnerability detection (VD) is core.") == "Vulnerability detection is core.")
        #expect(x.apply("Large language models (LLMs) do VD; LLMs cut FPRs.")
                == "Large language models do vulnerability detection; LLMs cut false positive rates.")
        #expect(x.apply("RQ1: does it work?") == "research question 1: does it work?")
    }

    @Test func builderSpeaksDefinedAbbreviationsAsWords() async {
        let paper = Paper(title: "T", source: .arxivHTML, blocks: [
            Block(id: "b0", kind: .paragraph([.text("Supervised fine-tuning (SFT) is common. We compare SFT with SFT-based CoT.", style: [])])),
        ])
        let spoken = await SpeechScriptBuilder(settings: SpeechSettings()).build(paper: paper).map(\.spokenText)
        #expect(spoken.contains("Supervised fine-tuning is common."))
        #expect(spoken.contains("We compare supervised fine-tuning with supervised fine-tuning-based CoT."), "\(spoken)")
        var off = SpeechSettings()
        off.expandAbbreviations = false
        let literal = await SpeechScriptBuilder(settings: off).build(paper: paper).map(\.spokenText)
        #expect(literal.contains("Supervised fine-tuning (S F T) is common."))
    }

    @Test func slashesAndVersions() {
        #expect(TextNormalizer.normalize("Java and C/C++ code") == "Java and C and C plus plus code")
        #expect(TextNormalizer.normalize("GPT-4o and Claude-4-Opus") == "G P T 4 o and Claude 4 Opus")
        #expect(TextNormalizer.normalize("CWE/CVE links") == "C W E or C V E links")
        #expect(TextNormalizer.normalize("IEEE Software") == "I triple E Software")
    }
}

@Suite struct ReversedAbbreviationTests {
    @Test func captionStyleDefinitions() {
        let defs = Dictionary(uniqueKeysWithValues: AbbreviationExpander.definitions(in:
            "Agents: SR (security researcher), CA (code author), M (moderator), and RB (review board). GPT (see text)."))
        #expect(defs["SR"] == "security researcher")
        #expect(defs["CA"] == "code author")
        #expect(defs["RB"] == "review board")
        #expect(defs["GPT"] == nil)
    }
}

@Suite struct PronunciationSplitTests {
    @Test func prefixHyphensAndGluedCapitals() {
        #expect(TextNormalizer.normalize("generic pre-training and re-ranking") == "generic pre training and re ranking")
        #expect(TextNormalizer.normalize("zero-shot fine-tuning") == "zero-shot fine-tuning")
        #expect(TextNormalizer.normalize("VulLLM and CodeBERT on macOS") == "Vul L L M and Code bert on mac O S")
    }
}

@Suite struct SymbolCleanupTests {
    @Test func symbolsDatesAndLeftovers() {
        #expect(TextNormalizer.normalize("The column #Auto counts pairs & items.") == "The column number of Auto counts pairs and items.")
        #expect(TextNormalizer.normalize("HumanEval pass@1 is 6.41") == "HumanEval pass at 1 is 6.41")
        #expect(TextNormalizer.normalize("Released 2021-03, trained on 10-20 GPUs") == "Released March 2021, trained on 10 to 20 G P Us")
        #expect(TextNormalizer.normalize("An arrow (↑) means higher.") == "An arrow (up arrow) means higher.")
        #expect(TextNormalizer.normalize("An arrow () means higher..") == "An arrow means higher.")
        #expect(TextNormalizer.normalize("Contact her at jane.doe@gmail.com.") == "Contact her at an email address.")
    }
}
