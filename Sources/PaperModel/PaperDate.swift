import Foundation

/// When a document was written or published, as far as its file or identifier tells.
/// An arXiv ID gives the month of first submission, a PDF's metadata gives the day it was made,
/// an EPUB's `dc:date` gives whatever precision the publisher wrote.
public struct PaperDate: Codable, Sendable, Hashable {
    public enum Precision: String, Codable, Sendable { case day, month, year }
    public enum Source: String, Codable, Sendable { case arxivID, pdfMetadata, epubMetadata }

    public var date: Date
    public var precision: Precision
    public var source: Source

    public init(date: Date, precision: Precision, source: Source) {
        self.date = date; self.precision = precision; self.source = source
    }
}

extension PaperDate {
    private static let utc = TimeZone(identifier: "UTC")!

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    /// Month of first submission from an arXiv ID: new style `2405.01234v2`, old style `hep-th/9901001`.
    public static func fromArxivID(_ rawID: String) -> PaperDate? {
        var id = rawID.trimmingCharacters(in: .whitespaces)
        if id.lowercased().hasPrefix("arxiv:") { id = String(id.dropFirst(6)) }
        let number = id.split(separator: "/").last.map(String.init) ?? id
        let digits = Array(number.prefix(4))
        guard digits.count == 4, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let yy = Int(String(digits[0...1])), let month = Int(String(digits[2...3])),
              (1...12).contains(month) else { return nil }
        // arXiv began in August 1991; two-digit years from 91 up are the 1990s.
        let year = yy >= 91 ? 1900 + yy : 2000 + yy
        guard let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: 1)),
              isPlausible(date) else { return nil }
        return PaperDate(date: date, precision: .month, source: .arxivID)
    }

    /// The PDF's creation date, or its modification date when it has none. Rejects dates before
    /// 1980 and after tomorrow, which come from broken producers or unset clocks.
    public static func fromPDFMetadata(creation: Date?, modification: Date?) -> PaperDate? {
        for candidate in [creation, modification].compactMap({ $0 }) where isPlausible(candidate) {
            return PaperDate(date: candidate, precision: .day, source: .pdfMetadata)
        }
        return nil
    }

    /// An EPUB `dc:date` value: `2004`, `2004-05`, `2004-05-17` or a full ISO 8601 timestamp.
    public static func fromEPUBDate(_ raw: String) -> PaperDate? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let datePart = text.prefix(10)
        let pieces = datePart.split(separator: "-").map(String.init)
        guard let first = pieces.first, first.count == 4, let year = Int(first) else { return nil }
        var components = DateComponents(year: year, month: 1, day: 1)
        var precision = Precision.year
        if pieces.count >= 2, let month = Int(pieces[1]), (1...12).contains(month) {
            components.month = month
            precision = .month
            if pieces.count >= 3, let day = Int(pieces[2].prefix(2)), (1...31).contains(day) {
                components.day = day
                precision = .day
            }
        }
        guard let date = utcCalendar.date(from: components), isPlausible(date) else { return nil }
        return PaperDate(date: date, precision: precision, source: .epubMetadata)
    }

    /// Picks the most telling date: the arXiv month wins over PDF metadata, because arXiv
    /// regenerates its PDFs and their creation date can be the day of download.
    public static func best(arxivID: String?, pdfCreation: Date?, pdfModification: Date?) -> PaperDate? {
        if let arxivID, let fromID = fromArxivID(arxivID) { return fromID }
        return fromPDFMetadata(creation: pdfCreation, modification: pdfModification)
    }

    private static func isPlausible(_ date: Date) -> Bool {
        let earliest = utcCalendar.date(from: DateComponents(year: 1980, month: 1, day: 1))!
        return date >= earliest && date <= Date().addingTimeInterval(86_400)
    }

    /// "7 Dec 2026", "May 2024" or "1999". Day dates from a PDF are instants and show in the
    /// device's time zone; month and year dates are calendar values and show as written.
    public var displayText: String {
        switch precision {
        case .day:
            var style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
            if source != .pdfMetadata { style.timeZone = Self.utc }
            return date.formatted(style)
        case .month:
            var style = Date.FormatStyle.dateTime.month(.abbreviated).year()
            style.timeZone = Self.utc
            return date.formatted(style)
        case .year:
            var style = Date.FormatStyle.dateTime.year()
            style.timeZone = Self.utc
            return date.formatted(style)
        }
    }

    /// The date with what it means: "Submitted May 2024" (arXiv), "Published 2004" (EPUB),
    /// "PDF dated 7 December 2026" (the file's own metadata, which for a draft is its build date).
    public var labelledText: String {
        switch source {
        case .arxivID: return "Submitted \(accessibilityText)"
        case .epubMetadata: return "Published \(accessibilityText)"
        case .pdfMetadata: return "PDF dated \(accessibilityText)"
        }
    }

    /// Spoken form for VoiceOver and the reader header: "7 December 2026", "May 2024", "1999".
    public var accessibilityText: String {
        var style: Date.FormatStyle
        switch precision {
        case .day: style = .dateTime.day().month(.wide).year()
        case .month: style = .dateTime.month(.wide).year()
        case .year: style = .dateTime.year()
        }
        if !(precision == .day && source == .pdfMetadata) { style.timeZone = Self.utc }
        return date.formatted(style)
    }
}
