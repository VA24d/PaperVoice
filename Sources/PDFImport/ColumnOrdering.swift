import CoreGraphics
import Foundation

/// Represents any layout element placed on a page before reading-order assembly.
enum PageElementKind: Sendable {
    case line(ExtractedLine)
    case equation(DetectedEquation)
    case table(DetectedTable)
    case figure(DetectedFigure)
}

struct PageElement: Sendable {
    var bounds: CGRect
    var kind: PageElementKind
    var forceFullWidth: Bool = false
}

enum ColumnLayout: Sendable {
    case singleColumn
    case twoColumn(gutterX: CGFloat)
}

enum ColumnOrdering {
    static func detectLayout(lines: [ExtractedLine], pageBounds: CGRect) -> ColumnLayout {
        let w = pageBounds.width
        guard w > 100 else { return .singleColumn }

        // Only consider non-rotated body-ish lines narrower than half the page
        let narrow = lines.filter { !$0.isRotated && !$0.insideGraphic && $0.bounds.width < w * 0.48 }
        guard narrow.count >= 6 else { return .singleColumn }

        var bestGutter: CGFloat = w * 0.5
        var bestScore = -1

        // Search candidate gutter x in [0.44W, 0.56W]
        var x = w * 0.44
        while x <= w * 0.56 {
            let left = narrow.filter { $0.maxX <= x + 4 }
            let right = narrow.filter { $0.minX >= x - 4 }
            if left.count >= 3 && right.count >= 3 {
                // Verify vertical overlap between left and right columns
                let leftMinY = left.map(\.minY).min() ?? 0
                let leftMaxY = left.map(\.maxY).max() ?? 0
                let rightMinY = right.map(\.minY).min() ?? 0
                let rightMaxY = right.map(\.maxY).max() ?? 0
                let overlap = min(leftMaxY, rightMaxY) - max(leftMinY, rightMinY)
                if overlap > 30 {
                    let score = min(left.count, right.count) * 100 - linesCrossing(x: x, in: narrow) * 50
                    if score > bestScore {
                        bestScore = score
                        bestGutter = x
                    }
                }
            }
            x += 4.0
        }

        return bestScore > 0 ? .twoColumn(gutterX: bestGutter) : .singleColumn
    }

    private static func linesCrossing(x: CGFloat, in lines: [ExtractedLine]) -> Int {
        lines.filter { $0.minX < x - 4 && $0.maxX > x + 4 }.count
    }

    static func orderElements(_ elements: [PageElement], layout: ColumnLayout, pageIndex: Int, pageBounds: CGRect) -> [PageElement] {
        guard !elements.isEmpty else { return [] }

        switch layout {
        case .singleColumn:
            return elements.sorted {
                if abs($0.bounds.midY - $1.bounds.midY) > 4 {
                    return $0.bounds.midY > $1.bounds.midY
                }
                return $0.bounds.minX < $1.bounds.minX
            }

        case .twoColumn(let gutterX):
            // On page 0, find the top of the two-column body so centered front-matter lines stay full-width
            var frontMatterBottomY: CGFloat?
            if pageIndex == 0 {
                let leftLines = elements.filter { $0.bounds.maxX <= gutterX + 6 && $0.bounds.width < pageBounds.width * 0.48 }
                let rightLines = elements.filter { $0.bounds.minX >= gutterX - 6 && $0.bounds.width < pageBounds.width * 0.48 }
                if let rMax = rightLines.map(\.bounds.maxY).max(),
                   let lMax = leftLines.map(\.bounds.maxY).max() {
                    // Two-column body starts near max(lMax, rMax) only where BOTH columns overlap vertically
                    let bodyStartY = min(lMax, rMax) + 12
                    frontMatterBottomY = bodyStartY
                }
            }

            enum ColumnClass {
                case fullWidth, left, right
            }

            func classify(_ el: PageElement) -> ColumnClass {
                if el.forceFullWidth { return .fullWidth }
                let b = el.bounds
                if let fmY = frontMatterBottomY, b.minY > fmY {
                    return .fullWidth
                }
                let crosses = b.minX < gutterX - 14 && b.maxX > gutterX + 14
                if crosses { return .fullWidth }
                if b.midX <= gutterX { return .left }
                return .right
            }

            var fullWidths: [PageElement] = []
            var lefts: [PageElement] = []
            var rights: [PageElement] = []

            for el in elements {
                switch classify(el) {
                case .fullWidth: fullWidths.append(el)
                case .left: lefts.append(el)
                case .right: rights.append(el)
                }
            }

            fullWidths.sort { $0.bounds.midY > $1.bounds.midY }
            lefts.sort {
                if abs($0.bounds.midY - $1.bounds.midY) > 4 { return $0.bounds.midY > $1.bounds.midY }
                return $0.bounds.minX < $1.bounds.minX
            }
            rights.sort {
                if abs($0.bounds.midY - $1.bounds.midY) > 4 { return $0.bounds.midY > $1.bounds.midY }
                return $0.bounds.minX < $1.bounds.minX
            }

            // Group contiguous full-width elements into vertical bands, emitting left then right between bands
            var ordered: [PageElement] = []
            var usedLeft = Set<Int>()
            var usedRight = Set<Int>()

            func emitColumns(above minY: CGFloat, below maxY: CGFloat) {
                for (idx, el) in lefts.enumerated() where !usedLeft.contains(idx) {
                    if el.bounds.midY <= maxY && el.bounds.midY >= minY {
                        ordered.append(el)
                        usedLeft.insert(idx)
                    }
                }
                for (idx, el) in rights.enumerated() where !usedRight.contains(idx) {
                    if el.bounds.midY <= maxY && el.bounds.midY >= minY {
                        ordered.append(el)
                        usedRight.insert(idx)
                    }
                }
            }

            var prevBandBottom = CGFloat.greatestFiniteMagnitude
            for fw in fullWidths {
                let bandTop = fw.bounds.maxY
                emitColumns(above: bandTop, below: prevBandBottom)
                ordered.append(fw)
                // Also emit any column elements sitting alongside this full-width band so nothing in (minY..<maxY) is dropped
                emitColumns(above: fw.bounds.minY, below: min(prevBandBottom, bandTop))
                prevBandBottom = min(prevBandBottom, fw.bounds.minY)
            }
            emitColumns(above: -CGFloat.greatestFiniteMagnitude, below: prevBandBottom)
            // Safety flush for any remaining elements
            emitColumns(above: -CGFloat.greatestFiniteMagnitude, below: CGFloat.greatestFiniteMagnitude)

            return ordered
        }
    }
}
