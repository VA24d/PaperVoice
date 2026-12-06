import Foundation
import Testing
import PaperModel
@testable import Annotations

@Suite struct AnnotationExcerptTests {
    private func paper() -> Paper {
        Paper(
            id: UUID(), title: "T", authors: [], arxivID: nil, source: .arxivHTML,
            blocks: [
                Block(id: "p1", kind: .paragraph([.text("Loss "), .math(latex: "\\sigma(r)", fallbackText: "σ(r)"), .text(" here.")]), role: .body),
                Block(id: "e1", kind: .equation(Equation(latex: "\\mathcal{L} = -\\sum_i x_i", number: "(1)")), role: .body),
                Block(id: "p2", kind: .paragraph([.text("Plain only.")]), role: .body)
            ],
            footnotes: []
        )
    }

    @Test func equationBlockGivesDisplayMath() throws {
        let p = paper()
        let anchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "e1", in: p))
        let pieces = try #require(AnnotationExcerpt.pieces(for: anchor, in: p))
        #expect(pieces == [.displayMath(latex: "\\mathcal{L} = -\\sum_i x_i", number: "(1)")])
    }

    @Test func wholeParagraphKeepsInlineMath() throws {
        let p = paper()
        let anchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "p1", in: p))
        let pieces = try #require(AnnotationExcerpt.pieces(for: anchor, in: p))
        #expect(pieces == [.text("Loss "), .inlineMath(latex: "\\sigma(r)", fallback: "σ(r)"), .text(" here.")])
    }

    @Test func plainTextHasNoPieces() throws {
        let p = paper()
        let anchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "p2", in: p))
        #expect(AnnotationExcerpt.pieces(for: anchor, in: p) == nil)
    }
}
