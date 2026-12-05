import CoreGraphics
import Foundation
import PDFKit

struct DetectedFigure: Sendable {
    var bounds: CGRect
    var fullBoundsWithCaption: CGRect
    var label: String?
    var captionText: String
    var imagePaths: [String]
    var consumedLineIDs: Set<Int>
}

enum FigureExtractor {
    private static let captionStartPattern = #"^(Figure|Fig\.?)\s+(\d+[a-zA-Z]?|[IVX]+)\s*[:.]\s*(.*)$"#

    static func extractFigures(
        page: PDFPage,
        extractedPage: ExtractedPage,
        bodyFontSize: CGFloat,
        tableBounds: [CGRect],
        tableConsumedLineIDs: Set<Int>,
        assetsDir: URL,
        figureCounter: inout Int
    ) -> [DetectedFigure] {
        let sortedLines = extractedPage.lines
            .filter { !$0.isRotated && !tableConsumedLineIDs.contains($0.id) }
            .sorted { $0.midY > $1.midY }

        var results: [DetectedFigure] = []
        var usedLineIDs = tableConsumedLineIDs
        var usedGraphicRects: [CGRect] = tableBounds

        // 1. Find all "Figure N:" / "Fig. N." captions
        let captionStarts = sortedLines.filter { line in
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.range(of: captionStartPattern, options: .regularExpression) != nil
        }

        for start in captionStarts {
            guard !usedLineIDs.contains(start.id) else { continue }

            // Collect multi-line caption continuation
            var capLines = [start]
            var cur = start
            for cand in sortedLines where cand.id != start.id && !usedLineIDs.contains(cand.id) {
                guard cand.midY < cur.minY + 2 else { continue }
                let gap = cur.minY - cand.maxY
                if gap > cur.fontSize * 1.4 { break }
                // Stop if column/width changes sharply from caption block
                if cand.minX < start.minX - 25 && cand.maxX < start.midX { break }
                if cand.fontSize > start.fontSize * 1.15 { break }
                // Stop if next line looks like a heading or another caption
                let ct = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if ct.range(of: captionStartPattern, options: .regularExpression) != nil { break }
                if ct.range(of: #"^\d+(?:\.\d+)*\s+[A-Z]"#, options: .regularExpression) != nil && cand.isBold { break }
                capLines.append(cand)
                cur = cand
            }

            let capBounds = capLines.dropFirst().reduce(start.bounds) { $0.union($1.bounds) }
            let capText = capLines
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)

            var label: String?
            if let regex = try? NSRegularExpression(pattern: #"^(?:Figure|Fig\.?)\s+(\d+[a-zA-Z]?|[IVX]+)"#),
               let m = regex.firstMatch(in: capText, range: NSRange(location: 0, length: (capText as NSString).length)) {
                label = "Figure " + (capText as NSString).substring(with: m.range(at: 1))
            }

            // 2. Locate the graphic region above the caption (primary) or below if nothing above
            let graphicBox = findGraphicRegion(
                forCaption: capBounds,
                extractedPage: extractedPage,
                bodyFontSize: bodyFontSize,
                excludedRects: usedGraphicRects,
                captionLineIDs: Set(capLines.map(\.id))
            )

            figureCounter += 1
            let relPath = "img/fig\(figureCounter).png"
            var imagePaths: [String] = []
            let cropBox = graphicBox ?? capBounds
            if let g = graphicBox,
               PageRenderer.saveCroppedPNG(page: page, region: g, scale: 2.5, assetsDir: assetsDir, relativePath: relPath) {
                imagePaths.append(relPath)
            }

            var consumed = Set(capLines.map(\.id))
            if let g = graphicBox {
                usedGraphicRects.append(g)
                for line in extractedPage.lines where !usedLineIDs.contains(line.id) {
                    let c = CGPoint(x: line.midX, y: line.midY)
                    if g.insetBy(dx: -4, dy: -4).contains(c) {
                        consumed.insert(line.id)
                    }
                }
            }
            usedLineIDs.formUnion(consumed)

            results.append(DetectedFigure(
                bounds: cropBox,
                fullBoundsWithCaption: cropBox.union(capBounds),
                label: label,
                captionText: capText,
                imagePaths: imagePaths,
                consumedLineIDs: consumed
            ))
        }

        return results
    }

    private static func findGraphicRegion(
        forCaption capBounds: CGRect,
        extractedPage: ExtractedPage,
        bodyFontSize: CGFloat,
        excludedRects: [CGRect],
        captionLineIDs: Set<Int>
    ) -> CGRect? {
        let pageW = extractedPage.pageBounds.width
        let pageH = extractedPage.pageBounds.height
        let isFullWidthCaption = capBounds.width > pageW * 0.50 || (capBounds.minX < pageW * 0.45 && capBounds.maxX > pageW * 0.55)
        let horizMinX = isFullWidthCaption ? 0 : max(0, capBounds.minX - 25)
        let horizMaxX = isFullWidthCaption ? pageW : min(pageW, capBounds.maxX + 25)

        // Find the upper boundary above the caption (either top of page or bottom of nearest body/heading line above)
        let maxSearchY: CGFloat = pageH * 0.94

        // Candidate XObjects + vector clusters sitting above caption
        let candidates = (extractedPage.xobjects.map(\.bounds) + extractedPage.vectorClusters).filter { rect in
            guard !excludedRects.contains(where: { $0.intersects(rect) }) else { return false }
            let hOverlap = min(rect.maxX, horizMaxX) - max(rect.minX, horizMinX)
            guard hOverlap > 15 else { return false }
            return rect.minY >= capBounds.maxY - 12 && rect.maxY <= maxSearchY
        }

        if !candidates.isEmpty {
            // Take candidates closest to the caption (within 40pt vertical gap chain)
            let sorted = candidates.sorted { $0.minY < $1.minY }
            var region = sorted[0]
            for c in sorted.dropFirst() {
                if c.minY - region.maxY <= 45 {
                    region = region.union(c)
                }
            }
            return region
        }

        // Fallback: if figure is pure vector+text (no XObject), look for diagram/small lines directly above caption
        let diagramLines = extractedPage.lines.filter { line in
            guard !line.isRotated, !captionLineIDs.contains(line.id) else { return false }
            guard line.minY > capBounds.maxY + 2 && line.maxY <= maxSearchY else { return false }
            guard line.minX >= horizMinX && line.maxX <= horizMaxX else { return false }
            return line.insideGraphic || line.fontSize < bodyFontSize * 0.92
        }
        if diagramLines.count >= 2 {
            let sorted = diagramLines.sorted { $0.minY < $1.minY }
            if sorted[0].minY - capBounds.maxY <= 55 {
                var region = sorted[0].bounds
                for l in sorted.dropFirst() {
                    if l.minY - region.maxY <= 35 {
                        region = region.union(l.bounds)
                    } else {
                        break
                    }
                }
                if region.height >= 30 {
                    return region
                }
            }
        }

        return nil
    }
}
