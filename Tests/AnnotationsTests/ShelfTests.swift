import Foundation
import Testing
import PaperModel

private func pdfPaper(words: Int, withAbstract: Bool) -> Paper {
    var blocks: [Block] = []
    if withAbstract {
        blocks.append(Block(id: "a", kind: .paragraph([.text("Abstract text.")]), role: .abstract))
    }
    let paragraph = String(repeating: "word ", count: 50)
    for i in 0..<(words / 50) {
        blocks.append(Block(id: "b\(i)", kind: .paragraph([.text(paragraph)]), role: .body))
    }
    return Paper(title: "T", source: .pdfOnDevice, blocks: blocks)
}

@Suite("Shelf classification")
struct ShelfTests {
    @Test("EPUB is a book, arXiv HTML is a paper")
    func sources() {
        #expect(Paper(title: "B", source: .epub).shelf == .book)
        #expect(Paper(title: "P", source: .arxivHTML).shelf == .paper)
    }

    @Test("PDF thresholds: abstract, 25k words without abstract, 60k always")
    func pdfHeuristic() {
        #expect(pdfPaper(words: 8_000, withAbstract: true).shelf == .paper)
        #expect(pdfPaper(words: 30_000, withAbstract: false).shelf == .book)
        #expect(pdfPaper(words: 30_000, withAbstract: true).shelf == .paper)
        #expect(pdfPaper(words: 70_000, withAbstract: true).shelf == .book)
        #expect(pdfPaper(words: 10_000, withAbstract: false).shelf == .paper)
    }

    @Test("Override wins and old paper.json decodes without it")
    func overrideAndDecoding() throws {
        var paper = Paper(title: "B", source: .epub)
        paper.shelfOverride = .paper
        #expect(paper.shelf == .paper)
        var plain = Paper(title: "P", source: .arxivHTML)
        let data = try JSONEncoder().encode(plain)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "shelfOverride")
        let stripped = try JSONSerialization.data(withJSONObject: json)
        plain = try JSONDecoder().decode(Paper.self, from: stripped)
        #expect(plain.shelfOverride == nil)
    }
}
