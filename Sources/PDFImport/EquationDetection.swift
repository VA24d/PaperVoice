import CoreGraphics
import Foundation
import PDFKit
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

struct DetectedEquation: Sendable {
    var bounds: CGRect
    var number: String?
    var rawText: String?
    var imagePath: String?
    var consumedLineIDs: Set<Int>
}

enum EquationDetector {
    private static let trailingNumberPattern = #"(?:^|\s)(\(\d{1,3}(?:\.\d{1,2})?\))$"#
    private static let mathFunctionTokens: Set<String> = [
        "log", "exp", "sin", "cos", "tan", "max", "min", "arg", "argmax", "argmin",
        "lim", "sup", "inf", "det", "dim", "ker", "mod", "prob", "odds", "conf",
        "tanh", "sigmoid", "softmax", "relu", "norm", "sign", "rank", "diag", "tr"
    ]
    private static let proseConnectorWords: Set<String> = [
        "where", "with", "and", "or", "for", "here", "since", "thus", "hence", "then", "when", "while"
    ]

    private struct ColumnEdgeTable {
        var single: (minX: CGFloat, maxX: CGFloat)
        var left: (minX: CGFloat, maxX: CGFloat)
        var right: (minX: CGFloat, maxX: CGFloat)
    }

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

        let colEdges = computeColumnEdgeTable(lines: lines, layout: layout, pageWidth: extractedPage.pageBounds.width)
        var results: [DetectedEquation] = []
        var usedLineIDs = excludedLineIDs

        // Precompute anchor Y positions only for valid numbered-equation candidates
        let eqAnchors: [(id: Int, midY: CGFloat, colMinX: CGFloat)] = lines.compactMap { l in
            let t = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqNum = extractTrailingNumber(t) else { return nil }
            let col = columnBounds(for: l.bounds, layout: layout, edges: colEdges, pageWidth: extractedPage.pageBounds.width)
            guard isNumberedEquationCandidate(line: l, trimmed: t, eqNumber: eqNum, colMinX: col.0, colMaxX: col.1) else {
                return nil
            }
            return (l.id, l.midY, col.0)
        }

        // Pass 1: numbered equations; Pass 2: unnumbered centered math
        for pass in 0..<2 {
            for line in lines {
                guard !usedLineIDs.contains(line.id) else { continue }
                let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                let (colMinX, colMaxX) = columnBounds(for: line.bounds, layout: layout, edges: colEdges, pageWidth: extractedPage.pageBounds.width)
                let eqNumber = extractTrailingNumber(trimmed)

                if pass == 0 {
                    guard let num = eqNumber,
                          isNumberedEquationCandidate(line: line, trimmed: trimmed, eqNumber: num, colMinX: colMinX, colMaxX: colMaxX) else {
                        continue
                    }
                } else {
                    let hasNearbyRule = extractedPage.horizontalRules.contains { rule in
                        rule.minX >= colMinX && rule.maxX <= colMaxX && abs(rule.midY - line.midY) <= 15
                    }
                    guard eqNumber == nil,
                          isUnnumberedEquationCandidate(line: line, trimmed: trimmed, colMinX: colMinX, colMaxX: colMaxX, hasNearbyRule: hasNearbyRule) else {
                        continue
                    }
                }

                // Expand cluster vertically to gather stacked fractions, summation limits, and wrapped pieces
                var cluster: [ExtractedLine] = [line]
                var clusterBox = line.bounds
                var changed = true
                while changed {
                    changed = false
                    for cand in lines where !usedLineIDs.contains(cand.id) && !cluster.contains(where: { $0.id == cand.id }) {
                        let candCol = columnBounds(for: cand.bounds, layout: layout, edges: colEdges, pageWidth: extractedPage.pageBounds.width)
                        guard abs(candCol.0 - colMinX) < 30 || cand.bounds.width > extractedPage.pageBounds.width * 0.5 else { continue }

                        let vOverlap = min(cand.maxY, clusterBox.maxY) - max(cand.minY, clusterBox.minY)
                        let vGap = max(cand.minY - clusterBox.maxY, clusterBox.minY - cand.maxY)
                        guard vOverlap >= -2 || vGap <= 5.5 else { continue }

                        let candTrimmed = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        let candHasMathFont = cand.spans.contains(where: \.isMathFont)
                        let candHasMathSymbols = containsDisplayMathSymbol(candTrimmed)
                        let candAtLeftEdge = cand.minX <= colMinX + 6

                        // Never pull left-aligned prose ("where", "The SFT term...", etc.) into an equation
                        if candAtLeftEdge && !candHasMathFont && !candHasMathSymbols {
                            continue
                        }
                        if candAtLeftEdge && proseConnectorWords.contains(candTrimmed.lowercased()) {
                            continue
                        }

                        // Reject multi-word prose lines even if slightly indented
                        let (dictCount, _, mathShare) = textCompositionStats(spans: cand.spans, text: candTrimmed)
                        if dictCount >= 3 && mathShare < 0.25 {
                            continue
                        }

                        // Never absorb a line carrying a different equation number "(n)"
                        if let otherNum = extractTrailingNumber(candTrimmed), otherNum != eqNumber {
                            continue
                        }

                        // Never steal fragments vertically closer to another equation-number anchor
                        let distToSelf = abs(cand.midY - line.midY)
                        let closerToOtherAnchor = eqAnchors.contains { anchor in
                            anchor.id != line.id
                                && abs(anchor.colMinX - colMinX) < 30
                                && abs(cand.midY - anchor.midY) + 2 < distToSelf
                        }
                        if closerToOtherAnchor { continue }

                        let isMathFragment = cand.minX > colMinX + 10
                            || candHasMathFont
                            || candHasMathSymbols
                            || candTrimmed.count <= 12
                        if isMathFragment {
                            cluster.append(cand)
                            clusterBox = clusterBox.union(cand.bounds)
                            changed = true
                        }
                    }
                }

                // Expand crop box to cover CoreGraphics math glyphs (e.g. Sigma in CMEX10) and fraction bars
                var cropBox = clusterBox
                for op in extractedPage.textOps where FontClassifier.isMathFont(op.baseFont) {
                    if op.position.x >= colMinX && op.position.x <= colMaxX &&
                        op.position.y >= clusterBox.minY - 8 && op.position.y <= clusterBox.maxY + 8 {
                        cropBox = cropBox.union(CGRect(x: op.position.x, y: op.position.y, width: op.fontSize, height: op.fontSize * 1.4))
                    }
                }
                var hasFractionRule = false
                for rule in extractedPage.horizontalRules {
                    if rule.minX >= colMinX && rule.maxX <= colMaxX &&
                        rule.midY >= clusterBox.minY - 4 && rule.midY <= clusterBox.maxY + 4 {
                        cropBox = cropBox.union(rule)
                        hasFractionRule = true
                    }
                }

                // Only populate rawText when the equation sits on a single baseline without stacked fractions/limits
                let midYs = cluster.map(\.midY)
                let ySpread = (midYs.max() ?? 0) - (midYs.min() ?? 0)
                let isSingleBaseline = ySpread <= bodyFontSize * 0.45 && !hasFractionRule

                var rawText: String? = nil
                if isSingleBaseline {
                    let orderedCluster = cluster.sorted {
                        if abs($0.midY - $1.midY) > 4 { return $0.midY > $1.midY }
                        return $0.minX < $1.minX
                    }
                    var txt = orderedCluster.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: " ")
                    if let num = eqNumber, txt.hasSuffix(num) {
                        txt = String(txt.dropLast(num.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if !txt.isEmpty {
                        rawText = txt
                    }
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
        }

        return results
    }

    // MARK: - Candidate Classification

    private static func isNumberedEquationCandidate(
        line: ExtractedLine,
        trimmed: String,
        eqNumber: String,
        colMinX: CGFloat,
        colMaxX: CGFloat
    ) -> Bool {
        guard trimmed.count > eqNumber.count else { return false }
        let exprText = String(trimmed.dropLast(eqNumber.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !exprText.isEmpty else { return false }

        // Reject lines ending with a sentence period before "(n)", e.g. "... Zhang et al. 2024a). (4)"
        if exprText.hasSuffix(".") || exprText.hasSuffix(").") || exprText.contains("et al.") {
            let (_, _, mathShare) = textCompositionStats(spans: line.spans, text: exprText)
            if mathShare < 0.40 && !containsDisplayMathSymbol(exprText) {
                return false
            }
        }

        let (dictWords, dictCharRatio, mathShare) = textCompositionStats(spans: line.spans, text: exprText)
        // Reject lines whose text is mostly dictionary words
        if dictWords >= 3 && dictCharRatio > 0.50 && mathShare < 0.35 {
            return false
        }

        let hasMathSymbols = containsDisplayMathSymbol(exprText)
        let isIndented = line.minX > colMinX + 12
        let colW = max(colMaxX - colMinX, 1)
        let isCenteredShort = abs(line.midX - (colMinX + colMaxX) * 0.5) < colW * 0.25 && exprText.count <= 60

        if mathShare >= 0.25 || hasMathSymbols {
            return dictWords <= 4 || mathShare >= 0.40
        }
        return (isIndented || isCenteredShort) && exprText.count <= 55 && dictWords <= 2
    }

    private static func isUnnumberedEquationCandidate(
        line: ExtractedLine,
        trimmed: String,
        colMinX: CGFloat,
        colMaxX: CGFloat,
        hasNearbyRule: Bool = false
    ) -> Bool {
        guard trimmed.count >= 3 && trimmed.count <= 80 else { return false }
        let hasMathSymbols = containsDisplayMathSymbol(trimmed)
        let (dictWords, dictCharRatio, mathShare) = textCompositionStats(spans: line.spans, text: trimmed)
        guard (mathShare >= 0.20 || line.spans.contains(where: \.isMathFont) || (hasNearbyRule && hasMathSymbols)) && hasMathSymbols else { return false }
        let maxDictWords = hasNearbyRule ? 4 : 2
        if dictWords > maxDictWords || (!hasNearbyRule && dictWords >= 2 && dictCharRatio > 0.45) { return false }

        let colW = max(colMaxX - colMinX, 1)
        let isIndented = line.minX > colMinX + 12
        let isCentered = abs(line.midX - (colMinX + colMaxX) * 0.5) < colW * 0.22
            && line.bounds.width < colW * 0.85
        return isIndented && isCentered
    }

    private static func textCompositionStats(spans: [ExtractedSpan], text: String) -> (dictWords: Int, dictCharRatio: Double, mathShare: Double) {
        var totalNonWS = 0
        var mathChars = 0
        for s in spans {
            let trimmed = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let count = trimmed.count
            totalNonWS += count
            if s.isMathFont {
                mathChars += count
            } else {
                mathChars += trimmed.filter { isMathChar($0) }.count
            }
        }
        let mathShare = totalNonWS > 0 ? Double(mathChars) / Double(totalNonWS) : 0

        let rawWords = text.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        var dictWords = 0
        var dictChars = 0
        for w in rawWords {
            let lower = w.lowercased()
            if mathFunctionTokens.contains(lower) { continue }
            if w.count >= 3 && isDictionaryWord(w) {
                dictWords += 1
                dictChars += w.count
            }
        }
        let dictCharRatio = totalNonWS > 0 ? Double(dictChars) / Double(totalNonWS) : 0
        return (dictWords, dictCharRatio, mathShare)
    }

    private static func isDictionaryWord(_ word: String) -> Bool {
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        let range = NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return range.location == NSNotFound
        #elseif canImport(UIKit)
        let checker = UITextChecker()
        let range = checker.rangeOfMisspelledWord(in: word, range: NSRange(location: 0, length: word.utf16.count), startingAt: 0, wrap: false, language: "en")
        return range.location == NSNotFound
        #else
        return false
        #endif
    }

    private static func isMathChar(_ c: Character) -> Bool {
        let chars: Set<Character> = [
            "=", "+", "−", "-", "×", "÷", "±", "∑", "∏", "∫", "∈", "∉", "∀", "∃",
            "≈", "≤", "≥", "≠", "→", "←", "↔", "↦", "≻", "≺", "σ", "λ", "θ",
            "α", "β", "γ", "δ", "ε", "μ", "π", "φ", "ψ", "ω", "∇", "∂", "∞", "√", "∆",
            "|", "/", "^", "_"
        ]
        return chars.contains(c)
    }

    // MARK: - Column Edge Estimation

    private static func computeColumnEdgeTable(lines: [ExtractedLine], layout: ColumnLayout, pageWidth: CGFloat) -> ColumnEdgeTable {
        switch layout {
        case .singleColumn:
            let minXs = lines.map(\.minX).sorted()
            let maxXs = lines.map(\.maxX).sorted()
            let l = minXs.isEmpty ? pageWidth * 0.08 : minXs[minXs.count / 10]
            let r = maxXs.isEmpty ? pageWidth * 0.92 : maxXs[(maxXs.count * 9) / 10]
            return ColumnEdgeTable(single: (l, r), left: (l, r), right: (l, r))
        case .twoColumn(let gutterX):
            let lLines = lines.filter { $0.maxX <= gutterX + 6 }
            let rLines = lines.filter { $0.minX >= gutterX - 6 }
            let lMin = lLines.map(\.minX).sorted()
            let lMax = lLines.map(\.maxX).sorted()
            let rMin = rLines.map(\.minX).sorted()
            let rMax = rLines.map(\.maxX).sorted()
            let leftCol = (
                lMin.isEmpty ? pageWidth * 0.08 : lMin[lMin.count / 10],
                lMax.isEmpty ? gutterX - 6 : lMax[(lMax.count * 9) / 10]
            )
            let rightCol = (
                rMin.isEmpty ? gutterX + 6 : rMin[rMin.count / 10],
                rMax.isEmpty ? pageWidth * 0.92 : rMax[(rMax.count * 9) / 10]
            )
            return ColumnEdgeTable(
                single: (leftCol.0, rightCol.1),
                left: leftCol,
                right: rightCol
            )
        }
    }

    private static func columnBounds(for rect: CGRect, layout: ColumnLayout, edges: ColumnEdgeTable, pageWidth: CGFloat) -> (CGFloat, CGFloat) {
        switch layout {
        case .singleColumn:
            return edges.single
        case .twoColumn(let gutterX):
            if rect.minX < gutterX - 14 && rect.maxX > gutterX + 14 {
                return edges.single
            } else if rect.midX <= gutterX {
                return edges.left
            } else {
                return edges.right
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
            "α", "β", "γ", "δ", "ε", "μ", "π", "φ", "ψ", "ω", "∇", "∂", "∞", "√", "∆"
        ]
        return text.contains { mathChars.contains($0) }
    }
}
