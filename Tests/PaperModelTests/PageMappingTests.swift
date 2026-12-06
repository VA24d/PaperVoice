import Testing
@testable import PaperModel

private func para(_ id: String, _ text: String, page: Int?) -> Block {
    Block(id: id, kind: .paragraph([.text(text)]), pageIndex: page)
}

@Suite("PDF page mapping")
struct PageMappingTests {
    let blocks = [
        para("a", "Alpha beta gamma delta epsilon zeta", page: 0),
        para("b", "Second paragraph on the first page here", page: 0),
        para("c", "Third paragraph starts page two now", page: 1),
        para("d", "Fifth paragraph lands on page four", page: 3),
    ]

    @Test func pageForBlock() {
        #expect(PDFPageMapping.pageIndex(forBlockID: "c", in: blocks) == 1)
        #expect(PDFPageMapping.pageIndex(forBlockID: "zzz", in: blocks) == nil)
    }

    @Test func missingPageUsesNeighbour() {
        var b = blocks
        b[2].pageIndex = nil
        #expect(PDFPageMapping.pageIndex(forBlockID: "c", in: b) == 0)
    }

    @Test func firstBlockOnPage() {
        #expect(PDFPageMapping.firstBlockID(onPage: 0, in: blocks) == "a")
        #expect(PDFPageMapping.firstBlockID(onPage: 1, in: blocks) == "c")
        // Page 3 (index 2) has no block start: next later page wins.
        #expect(PDFPageMapping.firstBlockID(onPage: 2, in: blocks) == "d")
        // Past the end: last block before.
        #expect(PDFPageMapping.firstBlockID(onPage: 9, in: blocks) == "d")
    }

    @Test func infersPagesFromText() {
        let old = blocks.map { b -> Block in var c = b; c.pageIndex = nil; return c }
        let texts = [
            "Alpha  beta gamma delta epsilon zeta Second paragraph on the first page here",
            "Third paragraph starts page two now",
            "figure only",
            "Fifth paragraph lands on page four",
        ]
        let map = PDFPageMapping.inferPageIndices(blocks: old, pageTexts: texts)
        #expect(map == ["a": 0, "b": 0, "c": 1, "d": 3])
        #expect(PDFPageMapping.firstBlockID(onPage: 1, in: old, inferred: map) == "c")
    }
}
