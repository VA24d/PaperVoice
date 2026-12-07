import Foundation
import Testing
@testable import PaperModel

private func utcComponents(_ date: Date) -> DateComponents {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.dateComponents([.year, .month, .day], from: date)
}

@Suite("Paper dates")
struct PaperDateTests {
    @Test func newStyleArxivIDGivesSubmissionMonth() throws {
        let date = try #require(PaperDate.fromArxivID("2405.01234v2"))
        #expect(date.precision == .month)
        #expect(date.source == .arxivID)
        let parts = utcComponents(date.date)
        #expect(parts.year == 2024 && parts.month == 5)
    }

    @Test func oldStyleArxivIDAndPrefix() throws {
        let date = try #require(PaperDate.fromArxivID("arXiv:hep-th/9901001"))
        let parts = utcComponents(date.date)
        #expect(parts.year == 1999 && parts.month == 1)
    }

    @Test func malformedArxivIDIsRejected() {
        #expect(PaperDate.fromArxivID("2413.00001") == nil)
        #expect(PaperDate.fromArxivID("abc") == nil)
    }

    @Test func pdfMetadataPrefersCreationAndRejectsImplausibleDates() throws {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let modified = Date(timeIntervalSince1970: 1_710_000_000)
        let date = try #require(PaperDate.fromPDFMetadata(creation: created, modification: modified))
        #expect(date.date == created && date.precision == .day)

        let epoch = Date(timeIntervalSince1970: 0)
        let fallback = try #require(PaperDate.fromPDFMetadata(creation: epoch, modification: modified))
        #expect(fallback.date == modified)
        #expect(PaperDate.fromPDFMetadata(creation: Date().addingTimeInterval(86_400 * 30), modification: nil) == nil)
    }

    @Test func arxivMonthWinsOverPDFMetadata() throws {
        let date = try #require(PaperDate.best(arxivID: "2312.00001", pdfCreation: .now, pdfModification: nil))
        #expect(date.source == .arxivID)
    }

    @Test func epubDatePrecision() throws {
        #expect(PaperDate.fromEPUBDate("2004")?.precision == .year)
        #expect(PaperDate.fromEPUBDate("2004-05")?.precision == .month)
        let full = try #require(PaperDate.fromEPUBDate("2004-05-17T00:00:00Z"))
        #expect(full.precision == .day)
        #expect(utcComponents(full.date).day == 17)
        #expect(PaperDate.fromEPUBDate("May 2004") == nil)
    }

    @Test func labelsSaySourceOfDate() throws {
        #expect(try #require(PaperDate.fromArxivID("2405.01234")).labelledText.hasPrefix("Submitted"))
        #expect(try #require(PaperDate.fromEPUBDate("2004")).labelledText == "Published 2004")
    }

    @Test func olderPaperJSONDecodesWithoutDate() throws {
        let paper = Paper(title: "T", source: .pdfOnDevice)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(paper)) as! [String: Any]
        json.removeValue(forKey: "documentDate")
        let decoded = try JSONDecoder().decode(Paper.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.documentDate == nil)
    }
}
