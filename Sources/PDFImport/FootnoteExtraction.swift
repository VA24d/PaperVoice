import CoreGraphics
import Foundation
import PaperModel

struct PageFootnotesResult: Sendable {
    var footnotes: [Footnote]
    var consumedLineIDs: Set<Int>
    var markToID: [String: String]
}

enum FootnoteExtractor {
    static func extractFootnotes(
        extractedPage: ExtractedPage,
        layout: ColumnLayout,
        bodyFontSize: CGFloat,
        excludedLineIDs: Set<Int>,
        footnoteCounter: inout Int
    ) -> PageFootnotesResult {
        let pageH = max(extractedPage.pageBounds.height, 1)
        let pageW = max(extractedPage.pageBounds.width, 1)

        // Footnotes live in the lower 32% of the page in smaller font (<= 0.92 * bodyFontSize, e.g. 9pt on 10pt body),
        // often underneath a short horizontal footnote separator rule.
        let candidates = extractedPage.lines.filter { line in
            guard !line.isRotated, !line.insideGraphic, !excludedLineIDs.contains(line.id) else { return false }
            let relY = line.midY / pageH
            guard relY <= 0.32 else { return false }
            return line.fontSize <= bodyFontSize * 0.92
        }
        guard !candidates.isEmpty else {
            return PageFootnotesResult(footnotes: [], consumedLineIDs: [], markToID: [:])
        }

        // Partition candidates by column so left-column and right-column footnotes don't interleave
        let groups: [[ExtractedLine]]
        switch layout {
        case .singleColumn:
            groups = [candidates.sorted { $0.midY > $1.midY }]
        case .twoColumn(let gutterX):
            let left = candidates.filter { $0.midX <= gutterX }.sorted { $0.midY > $1.midY }
            let right = candidates.filter { $0.midX > gutterX }.sorted { $0.midY > $1.midY }
            groups = [left, right]
        }

        var footnotes: [Footnote] = []
        var consumed = Set<Int>()
        var markToID: [String: String] = [:]

        for group in groups where !group.isEmpty {
            // Find footnote separator rules in this column's lower 35%
            let colMinX = group.map(\.minX).min() ?? 0
            let colMaxX = group.map(\.maxX).max() ?? pageW
            let separatorRules = extractedPage.horizontalRules.filter { rule in
                rule.midY / pageH <= 0.35
                    && rule.width >= 25 && rule.width <= pageW * 0.45
                    && rule.minX >= colMinX - 20 && rule.maxX <= colMaxX + 20
            }
            let maxRuleY = separatorRules.map(\.maxY).max()

            var activeMark: String?
            var activeLines: [ExtractedLine] = []

            func flushActive() {
                guard let mark = activeMark, !activeLines.isEmpty else { return }
                footnoteCounter += 1
                let fnID = "fn\(footnoteCounter)"
                let raw = activeLines
                    .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .joined(separator: " ")
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                let bodyText = stripLeadingMark(raw, mark: mark)
                footnotes.append(Footnote(id: fnID, mark: mark, content: [.text(bodyText)]))
                consumed.formUnion(activeLines.map(\.id))
                markToID[mark] = fnID
                activeMark = nil
                activeLines = []
            }

            for line in group {
                let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                // If there is a separator rule in this column, footnotes must be below it
                if let ruleY = maxRuleY, line.minY > ruleY + 4 {
                    continue
                }
                // Without a separator rule, restrict to bottom 18% of page to avoid figure/table small text
                if maxRuleY == nil && (line.midY / pageH) > 0.18 {
                    continue
                }

                if let mark = parseFootnoteStartMark(line: line, trimmed: trimmed) {
                    flushActive()
                    activeMark = mark
                    activeLines = [line]
                } else if activeMark != nil, let prev = activeLines.last {
                    let gap = prev.minY - line.maxY
                    if gap <= line.fontSize * 1.4 {
                        activeLines.append(line)
                    } else {
                        flushActive()
                    }
                }
            }
            flushActive()
        }

        return PageFootnotesResult(footnotes: footnotes, consumedLineIDs: consumed, markToID: markToID)
    }

    private static func parseFootnoteStartMark(line: ExtractedLine, trimmed: String) -> String? {
        // Check superscript first span
        if let first = line.spans.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }),
           first.isSuperscript {
            let m = first.text.trimmingCharacters(in: .whitespaces)
            if m.count <= 3, m.range(of: #"^(?:\d{1,2}|[*†‡§¶])$"#, options: .regularExpression) != nil {
                return m
            }
        }
        // Symbol mark: "*Corresponding author."
        if let firstChar = trimmed.first, "*†‡§¶".contains(firstChar), trimmed.count >= 4 {
            return String(firstChar)
        }
        // Numeric mark followed by capital letter, URL, or space+word: "1CWE: ...", "2For the...", "2https://..."
        if let regex = try? NSRegularExpression(pattern: #"^(\d{1,2})(?=\s*[A-Za-z]|https?://)"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) {
            let mark = (trimmed as NSString).substring(with: m.range(at: 1))
            // Ensure it's not a year or long number
            if let num = Int(mark), num >= 1 && num <= 50 {
                return mark
            }
        }
        return nil
    }

    private static func stripLeadingMark(_ text: String, mark: String) -> String {
        if text.hasPrefix(mark) {
            return String(text.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}
