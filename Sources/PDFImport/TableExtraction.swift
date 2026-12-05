import CoreGraphics
import Foundation
import PDFKit
import PaperModel
import Vision

struct DetectedTable: Sendable {
    var bounds: CGRect
    var fullBoundsWithCaption: CGRect
    var label: String?
    var captionText: String
    var rows: [[TableCell]]
    var headerRowCount: Int
    var noteTexts: [String]
    var imagePath: String?
    var consumedLineIDs: Set<Int>
}

enum TableExtractor {
    static func extractTables(
        page: PDFPage,
        extractedPage: ExtractedPage,
        layout: ColumnLayout,
        figureBounds: [CGRect],
        assetsDir: URL,
        tableCounter: inout Int
    ) async -> [DetectedTable] {
        guard #available(iOS 26, macOS 26, *) else { return [] }
        guard shouldRunTableVision(on: extractedPage) else { return [] }
        guard let cgImage = PageRenderer.renderPage(page, scale: 2.0) else { return [] }

        let observations: [DocumentObservation]
        do {
            let request = RecognizeDocumentsRequest()
            observations = try await request.perform(on: cgImage)
        } catch {
            return []
        }

        let visionTables = observations.flatMap { $0.document.tables }
        guard !visionTables.isEmpty else { return [] }

        let pageW = extractedPage.pageBounds.width
        let pageH = extractedPage.pageBounds.height
        var results: [DetectedTable] = []

        for vTable in visionTables {
            let nBox = vTable.boundingRegion.boundingBox.cgRect
            let tBounds = CGRect(
                x: nBox.origin.x * pageW,
                y: nBox.origin.y * pageH,
                width: nBox.width * pageW,
                height: nBox.height * pageH
            )
            guard tBounds.width >= 40, tBounds.height >= 20 else { continue }

            // Skip Vision false positives inside known Figure graphics unless a Table caption matches
            let captionMatch = findTableCaption(near: tBounds, in: extractedPage.lines, layout: layout, pageWidth: pageW)
            let overlapsFigure = figureBounds.contains { figBox in
                let inter = figBox.intersection(tBounds)
                let area = inter.isNull ? 0 : inter.width * inter.height
                return area > (tBounds.width * tBounds.height) * 0.5
            }
            if overlapsFigure && captionMatch == nil { continue }

            tableCounter += 1
            let relPath = "img/table\(tableCounter).png"
            let saved = PageRenderer.saveCroppedPNG(
                page: page,
                region: tBounds,
                scale: 2.5,
                assetsDir: assetsDir,
                relativePath: relPath
            )
            let imagePath = saved ? relPath : nil

            var consumed = Set<Int>()
            for line in extractedPage.lines {
                let center = CGPoint(x: line.midX, y: line.midY)
                if tBounds.insetBy(dx: -4, dy: -4).contains(center) {
                    consumed.insert(line.id)
                }
            }
            if let cap = captionMatch {
                consumed.formUnion(cap.lineIDs)
            }

            // Extract table notes (lines squeezed between table bottom and a caption below, or directly under table)
            let noteLines = findTableNotes(
                tableBounds: tBounds,
                captionBounds: captionMatch?.bounds,
                captionIsBelow: captionMatch?.isBelow ?? false,
                lines: extractedPage.lines,
                consumed: consumed
            )
            consumed.formUnion(noteLines.map(\.id))

            // Convert Vision cells to PaperModel.TableCell, preferring embedded PDF spans when aligned
            let allSpans = extractedPage.lines.flatMap(\.spans)
            let (rows, headerCount) = buildCells(
                from: vTable,
                pageW: pageW,
                pageH: pageH,
                pdfSpans: allSpans
            )

            let fullBounds = captionMatch.map { tBounds.union($0.bounds) } ?? tBounds
            results.append(DetectedTable(
                bounds: tBounds,
                fullBoundsWithCaption: fullBounds,
                label: captionMatch?.label,
                captionText: captionMatch?.text ?? "",
                rows: rows,
                headerRowCount: headerCount,
                noteTexts: noteLines.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) },
                imagePath: imagePath,
                consumedLineIDs: consumed
            ))
        }

        return results
    }

    private static func shouldRunTableVision(on page: ExtractedPage) -> Bool {
        let wideRules = page.horizontalRules.filter { $0.width >= 80 }
        if wideRules.count >= 3 { return true }
        let tableCaptionRegex = #"^(?:Table|TABLE)\s+(?:\d+|[IVX]+)\b"#
        if page.lines.contains(where: {
            $0.text.trimmingCharacters(in: .whitespaces).range(of: tableCaptionRegex, options: .regularExpression) != nil
        }) {
            return true
        }
        return false
    }

    @available(iOS 26, macOS 26, *)
    private static func buildCells(
        from vTable: DocumentObservation.Container.Table,
        pageW: CGFloat,
        pageH: CGFloat,
        pdfSpans: [ExtractedSpan]
    ) -> (rows: [[TableCell]], headerRowCount: Int) {
        var rows: [[TableCell]] = []
        var rowBoldFlags: [Bool] = []

        for vRow in vTable.rows {
            var cells: [TableCell] = []
            var boldCells = 0
            var nonEmptyCells = 0

            for vCell in vRow {
                let cNorm = vCell.content.boundingRegion.boundingBox.cgRect
                let cRect = CGRect(
                    x: cNorm.origin.x * pageW,
                    y: cNorm.origin.y * pageH,
                    width: cNorm.width * pageW,
                    height: cNorm.height * pageH
                )

                let matchedSpans = pdfSpans.filter { span in
                    let sc = CGPoint(x: span.bounds.midX, y: span.bounds.midY)
                    return cRect.insetBy(dx: -3, dy: -2).contains(sc)
                }

                let cellText: String
                let hasBold: Bool
                if !matchedSpans.isEmpty {
                    let sorted = matchedSpans.sorted {
                        if abs($0.bounds.midY - $1.bounds.midY) > 3 { return $0.bounds.midY > $1.bounds.midY }
                        return $0.bounds.minX < $1.bounds.minX
                    }
                    let joined = joinSpansText(sorted).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty {
                        cellText = joined
                        let boldCount = sorted.filter(\.isBold).count
                        hasBold = boldCount * 2 >= sorted.count
                    } else {
                        cellText = vCell.content.text.transcript.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                        hasBold = false
                    }
                } else {
                    cellText = vCell.content.text.transcript.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    hasBold = false
                }

                if !cellText.isEmpty {
                    nonEmptyCells += 1
                    if hasBold { boldCells += 1 }
                }

                let rowSpan = max(1, vCell.rowRange.count)
                let colSpan = max(1, vCell.columnRange.count)
                cells.append(TableCell(
                    content: cellText.isEmpty ? [] : [.text(cellText)],
                    isHeader: false,
                    colSpan: colSpan,
                    rowSpan: rowSpan
                ))
            }

            rows.append(cells)
            rowBoldFlags.append(nonEmptyCells > 0 && boldCells * 2 >= nonEmptyCells)
        }

        // Determine headerRowCount from leading bold rows (or row 0 if table has >= 2 rows)
        var headerCount = 0
        for isBold in rowBoldFlags {
            if isBold { headerCount += 1 } else { break }
        }
        if headerCount == 0 && rows.count >= 2 {
            headerCount = 1
        }
        for r in 0..<min(headerCount, rows.count) {
            for c in 0..<rows[r].count {
                rows[r][c].isHeader = true
            }
        }

        return (rows, headerCount)
    }

    private static func joinSpansText(_ spans: [ExtractedSpan]) -> String {
        var out = ""
        var prev: ExtractedSpan?
        for s in spans {
            if let p = prev {
                let sameLine = abs(p.bounds.midY - s.bounds.midY) <= max(p.fontSize, s.fontSize) * 0.5
                if sameLine {
                    let gap = s.bounds.minX - p.bounds.maxX
                    if gap > max(p.fontSize, s.fontSize) * 0.18 && !out.hasSuffix(" ") && !s.text.hasPrefix(" ") {
                        out += " "
                    }
                } else if !out.hasSuffix(" ") && !s.text.hasPrefix(" ") {
                    out += " "
                }
            }
            out += s.text
            prev = s
        }
        return out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private struct CaptionMatch {
        var label: String
        var text: String
        var bounds: CGRect
        var lineIDs: Set<Int>
        var isBelow: Bool
    }

    private static func findTableCaption(
        near tableBounds: CGRect,
        in lines: [ExtractedLine],
        layout: ColumnLayout,
        pageWidth: CGFloat
    ) -> CaptionMatch? {
        let pattern = #"^(Table|TABLE)\s+(\d+|[IVX]+)\s*[:.]\s*(.*)$"#
        let candidates = lines.filter { line in
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.range(of: pattern, options: .regularExpression) != nil else { return false }
            // Must overlap horizontally with table (or share full-width band)
            let hOverlap = min(line.maxX, tableBounds.maxX) - max(line.minX, tableBounds.minX)
            let sharesWidth = hOverlap > -40 || tableBounds.width > pageWidth * 0.55
            guard sharesWidth else { return false }
            let aboveGap = line.minY - tableBounds.maxY
            let belowGap = tableBounds.minY - line.maxY
            return (aboveGap >= -10 && aboveGap <= 55) || (belowGap >= -10 && belowGap <= 55)
        }

        // Also support IEEE two-line "TABLE I\nCAP..." style
        let bestStart = candidates.min { a, b in
            let da = min(abs(a.minY - tableBounds.maxY), abs(tableBounds.minY - a.maxY))
            let db = min(abs(b.minY - tableBounds.maxY), abs(tableBounds.minY - b.maxY))
            return da < db
        }
        guard let start = bestStart else { return nil }

        let isBelow = start.maxY <= tableBounds.minY + 10
        let sortedLines = lines.filter { !$0.isRotated }.sorted { $0.midY > $1.midY }
        var captionLines = [start]
        var cur = start
        for candidate in sortedLines where candidate.id != start.id {
            guard candidate.midY < cur.minY + 2 else { continue }
            let gap = cur.minY - candidate.maxY
            if gap > cur.fontSize * 1.4 { break }
            // Stop if we hit table itself
            if !isBelow && candidate.midY <= tableBounds.maxY + 2 { break }
            // Stop if caption indentation/width changes sharply into body prose
            if abs(candidate.minX - start.minX) > 35 && candidate.minX < start.minX - 15 { break }
            if candidate.fontSize > start.fontSize * 1.12 { break }
            captionLines.append(candidate)
            cur = candidate
        }

        let fullText = captionLines
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)

        var label = "Table"
        if let regex = try? NSRegularExpression(pattern: #"^(?:Table|TABLE)\s+(\d+|[IVX]+)"#, options: []),
           let m = regex.firstMatch(in: fullText, range: NSRange(location: 0, length: (fullText as NSString).length)) {
            label = "Table " + (fullText as NSString).substring(with: m.range(at: 1))
        }

        let bounds = captionLines.dropFirst().reduce(start.bounds) { $0.union($1.bounds) }
        return CaptionMatch(
            label: label,
            text: fullText,
            bounds: bounds,
            lineIDs: Set(captionLines.map(\.id)),
            isBelow: isBelow
        )
    }

    private static func findTableNotes(
        tableBounds: CGRect,
        captionBounds: CGRect?,
        captionIsBelow: Bool,
        lines: [ExtractedLine],
        consumed: Set<Int>
    ) -> [ExtractedLine] {
        guard captionIsBelow, let capBox = captionBounds else { return [] }
        return lines.filter { line in
            guard !consumed.contains(line.id) else { return false }
            let inBand = line.minY >= capBox.maxY - 2 && line.maxY <= tableBounds.minY + 4
            let withinX = line.minX >= tableBounds.minX - 25 && line.maxX <= tableBounds.maxX + 25
            return inBand && withinX && line.fontSize <= 9.5
        }.sorted { $0.midY > $1.midY }
    }
}
