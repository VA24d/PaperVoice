import Foundation
import Testing
import PaperModel
@testable import Annotations

@Suite("Issue annotations")
struct IssueTests {
    private func makePaper() -> Paper {
        let blocks: [Block] = [
            Block(id: "h1", kind: .heading(level: 2, number: "3.2", text: "Method"), role: .body),
            Block(id: "p1", kind: .paragraph([.text("First claim is shaky. Second claim is fine.")]), role: .body, pageIndex: 4)
        ]
        return Paper(title: "Draft", authors: [], source: .arxivHTML, blocks: blocks)
    }

    @Test("Issue round-trips through JSON")
    func roundTrip() throws {
        let paper = makePaper()
        let anchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "p1", in: paper))
        let resolvedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let a = Annotation(
            paperID: paper.id, anchor: anchor, kind: .issue, note: "Fix",
            issue: IssueInfo(status: .resolved, resolvedAt: resolvedAt)
        )
        let doc = PaperAnnotationsDocument(paperID: paper.id, annotations: [a])
        let decoded = try AnnotationStorage.decode(AnnotationStorage.encode(doc))
        #expect(decoded.annotations.first?.issue?.status == .resolved)
        #expect(decoded.annotations.first?.issue?.resolvedAt == resolvedAt)
        #expect(decoded.annotations.first?.isResolvedIssue == true)
    }

    @Test("JSON written before issues existed still decodes, with no issue")
    func oldJSON() throws {
        let paper = makePaper()
        let anchor = try #require(AnnotationAnchor.makeWholeBlock(blockID: "p1", in: paper))
        let plain = Annotation(paperID: paper.id, anchor: anchor, note: "old")
        let data = try AnnotationStorage.encode(PaperAnnotationsDocument(paperID: paper.id, annotations: [plain]))
        var obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var items = try #require(obj["annotations"] as? [[String: Any]])
        items[0].removeValue(forKey: "issue")
        obj["annotations"] = items
        let stripped = try JSONSerialization.data(withJSONObject: obj)
        let decoded = try AnnotationStorage.decode(stripped)
        #expect(decoded.annotations.count == 1)
        #expect(decoded.annotations[0].issue == nil)
        #expect(!decoded.annotations[0].isIssue)
    }

    @Test("Markdown export lists issues as a checklist with section and page")
    func checklist() throws {
        let paper = makePaper()
        let anchor = try #require(SentenceRangeResolver.sentenceAnchor(
            at: BlockTextPosition(blockID: "p1", inline: 0, offset: 2), in: paper
        ))
        let open = Annotation(paperID: paper.id, anchor: anchor, kind: .issue, note: "Cite a source.", issue: IssueInfo())
        let done = Annotation(
            paperID: paper.id,
            anchor: try #require(AnnotationAnchor.makeWholeBlock(blockID: "h1", in: paper)),
            kind: .issue, issue: IssueInfo(status: .resolved, resolvedAt: .now)
        )
        let list = MarkdownExporter.issuesChecklist(paper: paper, annotations: [open, done])
        #expect(list.contains("- [x] §3.2: “3.2 Method”"))
        #expect(list.contains("- [ ] §3.2, p. 5: “First claim is shaky.” — Cite a source."))
        #expect(!MarkdownExporter.issuesChecklist(paper: paper, annotations: [open, done], includeResolved: false).contains("[x]"))
        let md = MarkdownExporter.export(paper: paper, annotations: [open, done])
        #expect(md.contains("## Issues to Fix"))
    }
}
