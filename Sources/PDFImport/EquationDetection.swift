import CoreGraphics
import Foundation
import PDFKit

struct DetectedEquation: Sendable {
    var bounds: CGRect
    var number: String?
    var rawText: String
    var imagePath: String?
    var consumedLineIDs: Set<Int>
}

enum EquationDetector {
    private static let trailingNumberPattern = #"(\(\d+(?:\.\d+)?\))$"#
    private static let standaloneNumberPattern = #"^\(\d+(?:\.\d+)?\)$"#

    static func detectDisplayEquations(
        page: PDFPage,
        extractedPage: ExtractedPage,
        layout: ColumnLayout,
        bodyFontSize: CGFloat,
        excludedLineIDs: Set<Int>,
        assetsDir: URL,
        equationCounter: inout Int
    ) -> [DetectedEquation] {
        let lines = extractedPage.lines
            .filter { !$0.isRotated && !$0.insideGraphic && !excludedLineIDs.contains($0.id) }
            .sorted { $0.midY > $1.midY }

        guard !lines.isEmpty else { return [] }

        var results: [DetectedEquation] = []
        var usedLineIDs = excludedLineIDs

        // Collect all numbered-equation anchor Y positions per column so one equation never steals another's stacked pieces
        let eqAnchors: [(id: Int, midY: CGFloat, colMinX: CGFloat)] = lines.compactMap { l in
            let t = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard extractTrailingNumber(t) != nil else { return nil }
            let col = columnBounds(for: l.bounds, layout: layout, pageWidth: extractedPage.pageBounds.width)
            return (l.id, l.midY, col.0)
        }

        for line in lines {
            guard !usedLineIDs.contains(line.id) else { continue }
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let (colMinX, colMaxX) = columnBounds(for: line.bounds, layout: layout, pageWidth: extractedPage.pageBounds.width)
            let eqNumber = extractTrailingNumber(trimmed)
            let hasMathFont = line.spans.contains(where: \.isMathFont)
            let hasMathSymbols = containsDisplayMathSymbol(trimmed)
            let isIndented = line.minX > colMinX + 12
            let isCentered = abs(line.midX - (colMinX + colMaxX) * 0.5) < (colMaxX - colMinX) * 0.22
                && line.bounds.width < (colMaxX - colMinX) * 0.85

            // Trigger 1: line ends with "(n)" equation number and is either math-styled, indented, or has a gap before "(n)"
            let isNumberedEquation: Bool = {
                guard eqNumber != nil else { return false }
                // Avoid false positive on normal prose ending with "(1)" like "see (1)" unless indented or math-heavy
                if hasMathFont || hasMathSymbols || isIndented { return true }
                // Check if "(n)" is at right edge of column while text before it ended earlier
                if line.maxX >= colMaxX - 18 && trimmed.count < 70 { return true }
                return false
            }()

            // Trigger 2: unnumbered centered math expression
            let isUnnumberedCenteredMath: Bool = {
                guard eqNumber == nil, hasMathFont && hasMathSymbols else { return false }
                guard isIndented && isCentered && trimmed.count >= 3 && trimmed.count <= 80 else { return false }
                // Make sure it's not a regular sentence
                let wordCount = trimmed.split(separator: " ").filter { $0.count >= 4 && $0.allSatisfy(\.isLetter) }.count
                return wordCount <= 3
            }()

            guard isNumberedEquation || isUnnumberedCenteredMath else { continue }

            // Expand cluster vertically to gather stacked fractions, summation limits, and wrapped pieces
            var cluster: [ExtractedLine] = [line]
            var clusterBox = line.bounds
            var changed = true
            while changed {
                changed = false
                for cand in lines where !usedLineIDs.contains(cand.id) && !cluster.contains(where: { $0.id == cand.id }) {
                    // Must stay in the same horizontal column
                    let candCol = columnBounds(for: cand.bounds, layout: layout, pageWidth: extractedPage.pageBounds.width)
                    guard abs(candCol.0 - colMinX) < 30 || cand.bounds.width > extractedPage.pageBounds.width * 0.5 else { continue }

                    let vOverlap = min(cand.maxY, clusterBox.maxY) - max(cand.minY, clusterBox.minY)
                    let vGap = max(cand.minY - clusterBox.maxY, clusterBox.minY - cand.maxY)
                    guard vOverlap >= -2 || vGap <= 4.5 else { continue }

                    let candTrimmed = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Never pull normal left-aligned prose ("where", "sum of an SFT loss...", etc.) into an equation
                    let candIsProseStart = cand.minX <= colMinX + 8
                        && !cand.spans.contains(where: \.isMathFont)
                        && !containsDisplayMathSymbol(candTrimmed)
                    if candIsProseStart { continue }

                    // Never absorb a line carrying a different equation number "(n)"
                    if let otherNum = extractTrailingNumber(candTrimmed), otherNum != eqNumber {
                        continue
                    }

                    // Never steal fragments that are vertically closer to a different equation-number anchor in this column
                    let distToSelf = abs(cand.midY - line.midY)
                    let closerToOtherAnchor = eqAnchors.contains { anchor in
                        anchor.id != line.id
                            && abs(anchor.colMinX - colMinX) < 30
                            && abs(cand.midY - anchor.midY) + 2 < distToSelf
                    }
                    if closerToOtherAnchor { continue }

                    // Must be indented/math-font/short math token ("1", "n", "i=1", "odds_theta(...)")
                    let isMathFragment = cand.minX > colMinX + 10
                        || cand.spans.contains(where: \.isMathFont)
                        || candTrimmed.count <= 12
                    if isMathFragment {
                        cluster.append(cand)
                        clusterBox = clusterBox.union(cand.bounds)
                        changed = true
                    }
                }
            }

            // Expand crop box to cover any CoreGraphics math glyphs (like Sigma in CMEX10) and fraction bars in this vertical band
            var cropBox = clusterBox
            for op in extractedPage.textOps where FontClassifier.isMathFont(op.baseFont) {
                if op.position.x >= colMinX && op.position.x <= colMaxX &&
                    op.position.y >= clusterBox.minY - 8 && op.position.y <= clusterBox.maxY + 8 {
                    cropBox = cropBox.union(CGRect(x: op.position.x, y: op.position.y, width: op.fontSize, height: op.fontSize * 1.4))
                }
            }
            for rule in extractedPage.horizontalRules {
                if rule.minX >= colMinX && rule.maxX <= colMaxX &&
                    rule.midY >= clusterBox.minY - 4 && rule.midY <= clusterBox.maxY + 4 {
                    cropBox = cropBox.union(rule)
                }
            }

            let orderedCluster = cluster.sorted {
                if abs($0.midY - $1.midY) > 4 { return $0.midY > $1.midY }
                return $0.minX < $1.minX
            }
            var rawText = orderedCluster.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
            if let num = eqNumber {
                rawText = rawText.replacingOccurrences(of: num, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            }

            equationCounter += 1
            let relPath = "img/eq\(equationCounter).png"
            let saved = PageRenderer.saveCroppedPNG(
                page: page,
                region: cropBox,
                scale: 3.0,
                assetsDir: assetsDir,
                relativePath: relPath
            )

            let ids = Set(cluster.map(\.id))
            usedLineIDs.formUnion(ids)
            results.append(DetectedEquation(
                bounds: cropBox,
                number: eqNumber,
                rawText: rawText,
                imagePath: saved ? relPath : nil,
                consumedLineIDs: ids
            ))
        }

        return results
    }

    private static func columnBounds(for rect: CGRect, layout: ColumnLayout, pageWidth: CGFloat) -> (CGFloat, CGFloat) {
        switch layout {
        case .singleColumn:
            return (pageWidth * 0.08, pageWidth * 0.92)
        case .twoColumn(let gutterX):
            if rect.minX < gutterX - 14 && rect.maxX > gutterX + 14 {
                return (pageWidth * 0.08, pageWidth * 0.92)
            } else if rect.midX <= gutterX {
                return (pageWidth * 0.07, gutterX - 4)
            } else {
                return (gutterX + 4, pageWidth * 0.93)
            }
        }
    }

    private static func extractTrailingNumber(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: trailingNumberPattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
              match.numberOfRanges >= 2 else { return nil }
        return (trimmed as NSString).substring(with: match.range(at: 1))
    }

    static func containsDisplayMathSymbol(_ text: String) -> Bool {
        let mathChars: Set<Character> = [
            "=", "+", "−", "×", "÷", "±", "∑", "∏", "∫", "∈", "∉", "∀", "∃",
            "≈", "≤", "≥", "≠", "→", "←", "↔", "↦", "≻", "≺", "σ", "λ", "θ",
            "α", "β", "γ", "δ", "ε", "μ", "π", "φ", "ψ", "ω", "∇", "∂", "∞", "√"
        ]
        return text.contains { mathChars.contains($0) }
    }
}
