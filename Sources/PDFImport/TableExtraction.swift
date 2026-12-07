import CoreGraphics
import Foundation
import PDFKit
import PaperModel
import Vision
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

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

private struct TableToken {
    var text: String
    var bounds: CGRect
    var fontSize: CGFloat
    var isBold: Bool
    var isItalic: Bool
    var isSuperscript: Bool
}

private struct TableVisualRow {
    var midY: CGFloat
    var minY: CGFloat
    var maxY: CGFloat
    var tokens: [TableToken]
}

private struct CaptionMatch {
    var label: String
    var text: String
    var bounds: CGRect
    var lineIDs: Set<Int>
    var isBelow: Bool
}

enum TableExtractor {
    private static let captionStartPattern = #"^(?:Table|TABLE)\s+(\d+|[IVX]+)\s*(?:[:.]\s*(.*)|$)"#

    static func extractTables(
        page: PDFPage,
        extractedPage: ExtractedPage,
        layout: ColumnLayout,
        figureBounds: [CGRect],
        assetsDir: URL,
        tableCounter: inout Int
    ) async -> [DetectedTable] {
        let pageW = extractedPage.pageBounds.width
        let pageH = extractedPage.pageBounds.height

        // 1. Find all "Table N:" / "Table N." captions on the page
        let captions = findAllTableCaptions(in: extractedPage.lines, layout: layout, horizontalRules: extractedPage.horizontalRules)

        // 2. Find rule-bounded table regions matched to captions
        var candidateRegions: [(bounds: CGRect, caption: CaptionMatch?)] = []
        var claimedCaptionIDs = Set<Int>()
        var claimedRules = Set<Int>() // index into pageRules

        let pageRules = extractedPage.horizontalRules
            .filter { $0.width >= 35 }
            .sorted { $0.midY > $1.midY }

        // Helper to find rule stacks above or below a caption
        func candidateStacks(for cap: CaptionMatch) -> [(directionIsAbove: Bool, ruleIndices: [Int], bounds: CGRect)] {
            var stacks: [(Bool, [Int], CGRect)] = []
            let capIsWide = cap.bounds.width > pageW * 0.50

            func ruleMatchesHorizontally(_ rule: CGRect) -> Bool {
                if case .twoColumn(let gutterX) = layout, !capIsWide {
                    let capOnLeft = cap.bounds.midX <= gutterX
                    let ruleIsWide = rule.width > pageW * 0.50
                    if !ruleIsWide {
                        let ruleOnLeft = rule.midX <= gutterX
                        if capOnLeft != ruleOnLeft { return false }
                    }
                }
                let expandedCapMin = cap.bounds.minX - 150
                let expandedCapMax = cap.bounds.maxX + 150
                return min(rule.maxX, expandedCapMax) - max(rule.minX, expandedCapMin) > 20
            }

            // Direction 1: table above caption (anchor = lowest rule within 58pt above cap.maxY)
            let aboveAnchors = pageRules.enumerated().filter { idx, rule in
                !claimedRules.contains(idx)
                    && ruleMatchesHorizontally(rule)
                    && rule.minY >= cap.bounds.maxY - 4
                    && rule.minY - cap.bounds.maxY <= 58
            }
            if let anchor = aboveAnchors.min(by: { $0.element.minY < $1.element.minY }) {
                let bandMinX = anchor.element.minX - 8
                let bandMaxX = anchor.element.maxX + 8
                let anchorW = anchor.element.width
                // Find upper boundary (next caption above or section heading outside table)
                let stopAboveY: CGFloat = captions
                    .filter { $0.bounds.minY > cap.bounds.maxY + 4 && min($0.bounds.maxX + 120, bandMaxX) - max($0.bounds.minX - 120, bandMinX) > 20 }
                    .map(\.bounds.minY)
                    .min() ?? pageH

                var indices = [anchor.offset]
                var minY = anchor.element.minY
                var maxY = anchor.element.maxY
                for (idx, rule) in pageRules.enumerated() where idx != anchor.offset && !claimedRules.contains(idx) {
                    guard rule.midY > anchor.element.midY && rule.maxY < stopAboveY else { continue }
                    guard rule.minX >= bandMinX && rule.maxX <= bandMaxX && rule.width >= 25 else { continue }
                    // Avoid absorbing unrelated narrow rules far away
                    if rule.width < anchorW * 0.45 && rule.minY - maxY > 30 { continue }
                    indices.append(idx)
                    minY = min(minY, rule.minY)
                    maxY = max(maxY, rule.maxY)
                }
                let box = CGRect(x: anchor.element.minX, y: minY - 2, width: anchorW, height: (maxY - minY) + 4)
                stacks.append((true, indices, box))
            }

            // Direction 2: table below caption (anchor = highest rule within 45pt below cap.minY)
            let belowAnchors = pageRules.enumerated().filter { idx, rule in
                !claimedRules.contains(idx)
                    && ruleMatchesHorizontally(rule)
                    && rule.maxY <= cap.bounds.minY + 4
                    && cap.bounds.minY - rule.maxY <= 45
            }
            if let anchor = belowAnchors.max(by: { $0.element.maxY < $1.element.maxY }) {
                let bandMinX = anchor.element.minX - 8
                let bandMaxX = anchor.element.maxX + 8
                let anchorW = anchor.element.width
                let stopBelowY: CGFloat = captions
                    .filter { $0.bounds.maxY < cap.bounds.minY - 4 && min($0.bounds.maxX + 120, bandMaxX) - max($0.bounds.minX - 120, bandMinX) > 20 }
                    .map(\.bounds.maxY)
                    .max() ?? 0

                var indices = [anchor.offset]
                var minY = anchor.element.minY
                var maxY = anchor.element.maxY
                var minX = anchor.element.minX
                var maxX = anchor.element.maxX
                for (idx, rule) in pageRules.enumerated() where idx != anchor.offset && !claimedRules.contains(idx) {
                    guard rule.midY < anchor.element.midY && rule.minY > stopBelowY else { continue }
                    guard ruleMatchesHorizontally(rule) && rule.width >= 25 else { continue }
                    let overlapsBand = min(rule.maxX, maxX + 8) - max(rule.minX, minX - 8) >= 20
                    let containsAnchor = rule.minX <= anchor.element.minX + 8 && rule.maxX >= anchor.element.maxX - 8
                    let insideBand = rule.minX >= bandMinX && rule.maxX <= bandMaxX
                    guard insideBand || containsAnchor || overlapsBand else { continue }
                    // Stop if a narrow footnote rule sits far below a completed table
                    if rule.width < max(anchorW, maxX - minX) * 0.45 && minY - rule.maxY > 25 { continue }
                    indices.append(idx)
                    minY = min(minY, rule.minY)
                    maxY = max(maxY, rule.maxY)
                    minX = min(minX, rule.minX)
                    maxX = max(maxX, rule.maxX)
                }
                let box = CGRect(x: minX, y: minY - 2, width: maxX - minX, height: (maxY - minY) + 4)
                stacks.append((false, indices, box))
            }

            return stacks
        }

        // Solve captions with a single unambiguous rule stack first, then remaining captions
        for pass in 0..<2 {
            for (cIdx, cap) in captions.enumerated() where !claimedCaptionIDs.contains(cIdx) {
                let stacks = candidateStacks(for: cap).filter { $0.ruleIndices.count >= 2 }
                if pass == 0 && stacks.count != 1 { continue }
                guard let chosen = stacks.first else { continue }
                claimedCaptionIDs.insert(cIdx)
                for rIdx in chosen.ruleIndices { claimedRules.insert(rIdx) }
                let updatedCap = CaptionMatch(
                    label: cap.label,
                    text: cap.text,
                    bounds: cap.bounds,
                    lineIDs: cap.lineIDs,
                    isBelow: chosen.directionIsAbove
                )
                candidateRegions.append((chosen.bounds, updatedCap))
            }
        }

        // 3. Run Vision RecognizeDocumentsRequest to catch any additional tables (or unruled tables)
        if #available(iOS 26, macOS 26, *), shouldRunTableVision(on: extractedPage, captions: captions) {
            if let cgImage = PageRenderer.renderPage(page, scale: 2.0) {
                if let observations = try? await RecognizeDocumentsRequest().perform(on: cgImage) {
                    let visionTables = observations.flatMap { $0.document.tables }
                    for vTable in visionTables {
                        let nBox = vTable.boundingRegion.boundingBox.cgRect
                        let tBounds = CGRect(
                            x: nBox.origin.x * pageW,
                            y: nBox.origin.y * pageH,
                            width: nBox.width * pageW,
                            height: nBox.height * pageH
                        )
                        guard tBounds.width >= 40, tBounds.height >= 20 else { continue }

                        // Skip if already covered by a rule-bounded table
                        let overlapsExisting = candidateRegions.contains { existing in
                            let inter = existing.bounds.intersection(tBounds)
                            guard !inter.isNull else { return false }
                            let interArea = inter.width * inter.height
                            let minArea = min(existing.bounds.width * existing.bounds.height, tBounds.width * tBounds.height)
                            return interArea > minArea * 0.35
                        }
                        if overlapsExisting { continue }

                        // Match an unclaimed caption near this Vision region
                        var matchedCap: CaptionMatch?
                        if let cIdx = matchCaption(near: tBounds, in: captions, excluding: claimedCaptionIDs, pageWidth: pageW) {
                            let c = captions[cIdx]
                            claimedCaptionIDs.insert(cIdx)
                            matchedCap = CaptionMatch(
                                label: c.label,
                                text: c.text,
                                bounds: c.bounds,
                                lineIDs: c.lineIDs,
                                isBelow: c.bounds.maxY <= tBounds.minY + 12
                            )
                        }

                        // Skip Vision false positives inside Figure graphics unless a Table caption matches
                        let overlapsFigure = figureBounds.contains { figBox in
                            let inter = figBox.intersection(tBounds)
                            let area = inter.isNull ? 0 : inter.width * inter.height
                            return area > (tBounds.width * tBounds.height) * 0.5
                        }
                        if overlapsFigure && matchedCap == nil { continue }

                        candidateRegions.append((tBounds, matchedCap))
                    }
                }
            }
        }

        // 4. Fallback for unruled tables: remaining captions adjacent to aligned multi-column rows
        for (cIdx, cap) in captions.enumerated() where !claimedCaptionIDs.contains(cIdx) {
            if let unruled = findUnruledTableRegion(
                near: cap,
                page: page,
                extractedPage: extractedPage,
                layout: layout,
                figureBounds: figureBounds
            ) {
                claimedCaptionIDs.insert(cIdx)
                let updatedCap = CaptionMatch(
                    label: cap.label,
                    text: cap.text,
                    bounds: cap.bounds,
                    lineIDs: cap.lineIDs,
                    isBelow: unruled.captionIsBelow
                )
                candidateRegions.append((unruled.bounds, updatedCap))
            }
        }

        // 5. Build DetectedTable for each region strictly from PDF text tokens
        var results: [DetectedTable] = []
        // Sort regions top-to-bottom
        let sortedRegions = candidateRegions.sorted { $0.bounds.midY > $1.bounds.midY }

        for (tBounds, captionMatch) in sortedRegions {
            let tokens = extractPDFTokens(page: page, region: tBounds, textOps: extractedPage.textOps)
            guard !tokens.isEmpty else { continue }

            let visualRows = groupTokensIntoRows(tokens)
            guard !visualRows.isEmpty else { continue }

            let rulesInTable = pageRules.filter { rule in
                rule.midY >= tBounds.minY - 3 && rule.midY <= tBounds.maxY + 3
                    && min(rule.maxX, tBounds.maxX + 8) - max(rule.minX, tBounds.minX - 8) >= 20
            }

            let (rows, headerCount) = buildGrid(
                from: visualRows,
                rules: rulesInTable,
                tableBounds: tBounds
            )
            guard !rows.isEmpty else { continue }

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
                if tBounds.insetBy(dx: -4, dy: -3).contains(center) {
                    consumed.insert(line.id)
                } else {
                    // Also consume lines whose tokens were inside tBounds (handles lines whose bounds straddle slightly)
                    let inter = line.bounds.intersection(tBounds)
                    if !inter.isNull && (inter.width * inter.height) > (line.bounds.width * line.bounds.height) * 0.5 {
                        consumed.insert(line.id)
                    }
                }
            }
            if let cap = captionMatch {
                consumed.formUnion(cap.lineIDs)
            }

            let noteLines = findTableNotes(
                tableBounds: tBounds,
                captionBounds: captionMatch?.bounds,
                captionIsBelow: captionMatch?.isBelow ?? false,
                lines: extractedPage.lines,
                consumed: consumed
            )
            consumed.formUnion(noteLines.map(\.id))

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

    private static func shouldRunTableVision(on page: ExtractedPage, captions: [CaptionMatch]) -> Bool {
        if !captions.isEmpty { return true }
        let wideRules = page.horizontalRules.filter { $0.width >= 50 }
        return wideRules.count >= 2
    }

    // MARK: - Caption Detection

    private static func findAllTableCaptions(
        in lines: [ExtractedLine],
        layout: ColumnLayout,
        horizontalRules: [CGRect]
    ) -> [CaptionMatch] {
        let sorted = lines.filter { !$0.isRotated }.sorted { $0.midY > $1.midY }
        var matches: [CaptionMatch] = []
        var usedIDs = Set<Int>()

        for start in sorted {
            guard !usedIDs.contains(start.id) else { continue }
            let t = start.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.range(of: captionStartPattern, options: .regularExpression) != nil else { continue }

            let startIsWide: Bool = {
                if case .twoColumn(let gutterX) = layout {
                    return start.minX < gutterX - 14 && start.maxX > gutterX + 14
                }
                return true
            }()

            var capLines = [start]
            var cur = start
            var capBox = start.bounds

            for cand in sorted where cand.id != start.id && !usedIDs.contains(cand.id) {
                guard cand.midY < cur.minY + 2 else { continue }
                let gap = cur.minY - cand.maxY
                if gap > cur.fontSize * 1.4 { break }

                // Enforce same column in two-column layouts
                if case .twoColumn(let gutterX) = layout, !startIsWide {
                    let startLeft = start.midX <= gutterX
                    let candLeft = cand.midX <= gutterX
                    let candIsWide = cand.minX < gutterX - 14 && cand.maxX > gutterX + 14
                    if !candIsWide && startLeft != candLeft { continue }
                }

                // Must horizontally overlap the caption block
                let hOverlap = min(cand.maxX, capBox.maxX) - max(cand.minX, capBox.minX)
                if hOverlap < 20 { continue }

                // Stop if a horizontal rule sits between cur and cand
                let ruleBetween = horizontalRules.contains { rule in
                    rule.width >= 35
                        && rule.midY < cur.minY + 1 && rule.midY > cand.maxY - 1
                        && min(rule.maxX, capBox.maxX + 20) - max(rule.minX, capBox.minX - 20) > 20
                }
                if ruleBetween { break }

                let ct = cand.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if ct.range(of: captionStartPattern, options: .regularExpression) != nil { break }
                if ct.range(of: #"^(?:\d+(?:\.\d+)*|[A-Z](?:\.\d+)*)\s+[A-Z]"#, options: .regularExpression) != nil && cand.isBold { break }
                if cand.fontSize > start.fontSize * 1.12 { break }
                if abs(cand.minX - start.minX) > 35 && cand.minX < start.minX - 15 { break }

                capLines.append(cand)
                cur = cand
                capBox = capBox.union(cand.bounds)
            }

            let fullText = capLines
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)

            var label = "Table"
            if let regex = try? NSRegularExpression(pattern: #"^(?:Table|TABLE)\s+(\d+|[IVX]+)"#, options: []),
               let m = regex.firstMatch(in: fullText, range: NSRange(location: 0, length: (fullText as NSString).length)) {
                label = "Table " + (fullText as NSString).substring(with: m.range(at: 1))
            }

            let lineIDs = Set(capLines.map(\.id))
            usedIDs.formUnion(lineIDs)
            matches.append(CaptionMatch(
                label: label,
                text: fullText,
                bounds: capBox,
                lineIDs: lineIDs,
                isBelow: true
            ))
        }

        return matches
    }

    private static func matchCaption(
        near tableBounds: CGRect,
        in captions: [CaptionMatch],
        excluding claimed: Set<Int>,
        pageWidth: CGFloat
    ) -> Int? {
        var bestIdx: Int?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (idx, cap) in captions.enumerated() where !claimed.contains(idx) {
            let hOverlap = min(cap.bounds.maxX, tableBounds.maxX) - max(cap.bounds.minX, tableBounds.minX)
            let sharesWidth = hOverlap > -40 || tableBounds.width > pageWidth * 0.55
            guard sharesWidth else { continue }
            let aboveGap = cap.bounds.minY - tableBounds.maxY
            let belowGap = tableBounds.minY - cap.bounds.maxY
            guard (aboveGap >= -10 && aboveGap <= 55) || (belowGap >= -10 && belowGap <= 55) else { continue }
            let d = min(abs(aboveGap), abs(belowGap))
            if d < bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    // MARK: - Unruled Table Fallback

    private static func findUnruledTableRegion(
        near cap: CaptionMatch,
        page: PDFPage,
        extractedPage: ExtractedPage,
        layout: ColumnLayout,
        figureBounds: [CGRect]
    ) -> (bounds: CGRect, captionIsBelow: Bool)? {
        let pageW = extractedPage.pageBounds.width
        let capIsWide = cap.bounds.width > pageW * 0.50

        func inSameBand(_ line: ExtractedLine) -> Bool {
            guard !line.isRotated, !cap.lineIDs.contains(line.id) else { return false }
            if case .twoColumn(let gutterX) = layout, !capIsWide {
                let capLeft = cap.bounds.midX <= gutterX
                let lineLeft = line.midX <= gutterX
                let lineWide = line.minX < gutterX - 14 && line.maxX > gutterX + 14
                if !lineWide && capLeft != lineLeft { return false }
            }
            return true
        }

        // Check lines immediately above or below the caption
        let aboveLines = extractedPage.lines
            .filter { inSameBand($0) && $0.minY >= cap.bounds.maxY - 2 && $0.minY - cap.bounds.maxY <= 220 }
            .sorted { $0.minY < $1.minY } // bottom-up from caption
        let belowLines = extractedPage.lines
            .filter { inSameBand($0) && $0.maxY <= cap.bounds.minY + 2 && cap.bounds.minY - $0.maxY <= 220 }
            .sorted { $0.midY > $1.midY } // top-down from caption

        for (lines, isAbove) in [(aboveLines, true), (belowLines, false)] {
            guard lines.count >= 2 else { continue }
            var rowBox = CGRect.null
            var multiColRows = 0
            var prevY: CGFloat?
            for line in lines {
                if let py = prevY, abs(line.midY - py) > 26 { break }
                let rowBounds = line.bounds
                let tokens = extractPDFTokens(page: page, region: rowBounds.insetBy(dx: -2, dy: -1), textOps: extractedPage.textOps)
                if tokens.count >= 2 {
                    multiColRows += 1
                    rowBox = rowBox.isNull ? rowBounds : rowBox.union(rowBounds)
                    prevY = line.midY
                } else if multiColRows >= 2 {
                    break
                } else {
                    break
                }
            }
            if multiColRows >= 2, !rowBox.isNull {
                let overlapsFig = figureBounds.contains { fig in
                    let inter = fig.intersection(rowBox)
                    return !inter.isNull && (inter.width * inter.height) > (rowBox.width * rowBox.height) * 0.5
                }
                if !overlapsFig {
                    return (rowBox, isAbove)
                }
            }
        }
        return nil
    }

    // MARK: - PDF Text Tokenization (Exact Character Bounds, Never OCR)

    private static func extractPDFTokens(
        page: PDFPage,
        region: CGRect,
        textOps: [ExtractedTextOp]
    ) -> [TableToken] {
        guard let attr = page.attributedString, attr.length > 0 else { return [] }
        let cropOrigin = page.bounds(for: .cropBox).origin
        let full = attr.string as NSString
        let lineStrs = full.components(separatedBy: "\n")
        let expandedRegion = region.insetBy(dx: -6, dy: -4)

        var tokens: [TableToken] = []
        var pos = 0

        for lineStr in lineStrs {
            let len = lineStr.utf16.count
            let lineRange = NSRange(location: pos, length: len)
            pos += len + 1

            guard len > 0, !lineStr.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard let lineSel = page.selection(for: lineRange) else { continue }
            let lb = lineSel.bounds(for: page).offsetBy(dx: -cropOrigin.x, dy: -cropOrigin.y)
            guard !lb.isNull, !lb.isEmpty, lb.intersects(expandedRegion) else { continue }

            struct CharInfo {
                var ch: String
                var rect: CGRect
                var isWS: Bool
                var fontSize: CGFloat
                var isBold: Bool
                var isItalic: Bool
            }

            var chars: [CharInfo] = []
            chars.reserveCapacity(len)

            for idx in lineRange.location..<(lineRange.location + lineRange.length) {
                let ch = full.substring(with: NSRange(location: idx, length: 1))
                let isWS = ch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let sb = page.selection(for: NSRange(location: idx, length: 1))?
                    .bounds(for: page)
                    .offsetBy(dx: -cropOrigin.x, dy: -cropOrigin.y) ?? .zero
                let nsFont = attr.attribute(.font, at: idx, effectiveRange: nil) as? PlatformFont
                let fsize = nsFont?.pointSize ?? 9.0
                chars.append(CharInfo(ch: ch, rect: sb, isWS: isWS, fontSize: fsize, isBold: false, isItalic: false))
            }

            var curText = ""
            var curRect = CGRect.null
            var curMaxFont: CGFloat = 0
            var lastNonWS: CharInfo?
            var sawSpaceSinceLast = false

            func flushToken() {
                let trimmed = curText.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !curRect.isNull else {
                    curText = ""
                    curRect = .null
                    curMaxFont = 0
                    return
                }
                let center = CGPoint(x: curRect.midX, y: curRect.midY)
                guard region.insetBy(dx: 6, dy: 3).contains(center) else {
                    curText = ""
                    curRect = .null
                    curMaxFont = 0
                    return
                }
                let matchedOp = matchTokenOp(bounds: curRect, in: textOps)
                let fontName = matchedOp?.baseFont ?? ""
                let fsize = matchedOp?.fontSize ?? curMaxFont
                let isBold = FontClassifier.isBoldFont(fontName)
                let isItalic = FontClassifier.isItalicFont(fontName)
                tokens.append(TableToken(
                    text: trimmed,
                    bounds: curRect,
                    fontSize: fsize,
                    isBold: isBold,
                    isItalic: isItalic,
                    isSuperscript: false
                ))
                curText = ""
                curRect = .null
                curMaxFont = 0
            }

            for ci in chars {
                if ci.isWS {
                    sawSpaceSinceLast = true
                    continue
                }
                guard !ci.rect.isNull, !ci.rect.isEmpty else { continue }

                var effectiveRect = ci.rect
                var shouldSplit = false

                if let prev = lastNonWS {
                    let refSize = max(prev.fontSize, ci.fontSize, 6.0)
                    let yJump = abs(ci.rect.midY - prev.rect.midY)
                    let xGap = ci.rect.minX - prev.rect.maxX
                    let xBackward = ci.rect.minX < prev.rect.minX - refSize * 0.5
                    let prevWide = prev.rect.width > prev.fontSize * 1.45
                    let selfWide = ci.rect.width > ci.fontSize * 1.45

                    if yJump > refSize * 0.55 || xGap > refSize * 0.60 || xBackward || (prevWide && selfWide) {
                        shouldSplit = true
                    }

                    if selfWide {
                        let approxW = ci.fontSize * 0.6
                        if prevWide || xGap > refSize * 0.60 || yJump > refSize * 0.55 {
                            effectiveRect = CGRect(x: ci.rect.maxX - approxW, y: ci.rect.minY, width: approxW, height: ci.rect.height)
                        } else {
                            effectiveRect = CGRect(x: ci.rect.minX, y: ci.rect.minY, width: approxW, height: ci.rect.height)
                        }
                    }
                } else if ci.rect.width > ci.fontSize * 1.45 {
                    effectiveRect = CGRect(x: ci.rect.minX, y: ci.rect.minY, width: ci.fontSize * 0.6, height: ci.rect.height)
                }

                if shouldSplit {
                    flushToken()
                    sawSpaceSinceLast = false
                } else if sawSpaceSinceLast && !curText.isEmpty {
                    curText += " "
                    sawSpaceSinceLast = false
                }

                curText += ci.ch
                curRect = curRect.isNull ? effectiveRect : curRect.union(effectiveRect)
                curMaxFont = max(curMaxFont, ci.fontSize)
                lastNonWS = CharInfo(
                    ch: ci.ch,
                    rect: effectiveRect,
                    isWS: false,
                    fontSize: ci.fontSize,
                    isBold: ci.isBold,
                    isItalic: ci.isItalic
                )
            }
            flushToken()
        }

        return tokens
    }

    private static func matchTokenOp(bounds: CGRect, in textOps: [ExtractedTextOp]) -> ExtractedTextOp? {
        var best: ExtractedTextOp?
        var bestScore = CGFloat.greatestFiniteMagnitude
        for op in textOps {
            let dy = abs(op.position.y - bounds.minY)
            if dy > 8 { continue }
            guard op.position.x >= bounds.minX - 6 && op.position.x <= bounds.maxX + 4 else { continue }
            let dx = abs(op.position.x - bounds.minX)
            let score = dy * 4 + dx * 1.5
            if score < bestScore {
                bestScore = score
                best = op
            }
        }
        return best
    }

    // MARK: - Row & Column Grid Construction

    private static func groupTokensIntoRows(_ tokens: [TableToken]) -> [TableVisualRow] {
        let sorted = tokens.sorted {
            if abs($0.bounds.midY - $1.bounds.midY) > 2.5 { return $0.bounds.midY > $1.bounds.midY }
            return $0.bounds.minX < $1.bounds.minX
        }

        var rows: [TableVisualRow] = []
        for tok in sorted {
            let tol = max(tok.fontSize * 0.45, 3.5)
            if let lastIdx = rows.indices.last, abs(tok.bounds.midY - rows[lastIdx].midY) <= tol {
                rows[lastIdx].tokens.append(tok)
                rows[lastIdx].minY = min(rows[lastIdx].minY, tok.bounds.minY)
                rows[lastIdx].maxY = max(rows[lastIdx].maxY, tok.bounds.maxY)
                let ys = rows[lastIdx].tokens.map(\.bounds.midY)
                rows[lastIdx].midY = ys.reduce(0, +) / CGFloat(ys.count)
            } else {
                rows.append(TableVisualRow(
                    midY: tok.bounds.midY,
                    minY: tok.bounds.minY,
                    maxY: tok.bounds.maxY,
                    tokens: [tok]
                ))
            }
        }

        for i in rows.indices {
            rows[i].tokens.sort { $0.bounds.minX < $1.bounds.minX }
        }
        return rows
    }

    private static func buildGrid(
        from visualRows: [TableVisualRow],
        rules: [CGRect],
        tableBounds: CGRect
    ) -> (rows: [[TableCell]], headerRowCount: Int) {
        guard !visualRows.isEmpty else { return ([], 0) }

        // 1. Determine headerRowCount from booktabs horizontal rules
        let sortedRules = rules.sorted { $0.midY > $1.midY }
        let maxRuleW = sortedRules.map(\.width).max() ?? tableBounds.width
        var headerRowCount = 0

        if sortedRules.count >= 2 {
            let topRuleY = sortedRules.first!.midY
            let botRuleY = sortedRules.last!.midY
            // First full-width mid-rule strictly between topRule and bottomRule
            if let firstMidRule = sortedRules.first(where: {
                $0.width >= maxRuleW * 0.78 && $0.midY < topRuleY - 6 && $0.midY > botRuleY + 6
            }) {
                headerRowCount = visualRows.prefix(while: { $0.midY > firstMidRule.midY }).count
            }
        }
        if headerRowCount == 0 && sortedRules.count < 2 && visualRows.count >= 2 {
            // Unruled table: leading bold rows, or row 0 if multi-column
            for row in visualRows {
                if row.tokens.allSatisfy(\.isBold) {
                    headerRowCount += 1
                } else {
                    break
                }
            }
        }

        // 2. Compute column intervals from body rows (>= 2 tokens) + leaf header row
        var colTokens: [TableToken] = []
        if headerRowCount > 0 && headerRowCount <= visualRows.count {
            let leafHeader = visualRows[headerRowCount - 1]
            if leafHeader.tokens.count >= 2 {
                colTokens.append(contentsOf: leafHeader.tokens)
            }
        }
        for row in visualRows.dropFirst(headerRowCount) where row.tokens.count >= 2 {
            colTokens.append(contentsOf: row.tokens)
        }

        let columns = clusterColumnIntervals(from: colTokens)
        let multiTokenRowCount = visualRows.filter { $0.tokens.count >= 2 }.count

        // 3. Single-column table (e.g., prompt / reasoning comparison boxes)
        if columns.count <= 1 || (sortedRules.count <= 2 && multiTokenRowCount * 3 < visualRows.count) {
            return buildSingleColumnRows(visualRows: visualRows, rules: sortedRules, headerRowCount: headerRowCount)
        }

        // 4. Multi-column table
        let numCols = columns.count
        var gridRows: [[TableCell]] = []

        for (rIdx, vRow) in visualRows.enumerated() {
            let isHeader = rIdx < headerRowCount

            // Super-header row (e.g. "τ | False Positives | Metrics (%)")
            if isHeader && rIdx < headerRowCount - 1 {
                let nextMidY = visualRows[rIdx + 1].midY
                let cmidRules = sortedRules.filter {
                    $0.midY < vRow.midY && $0.midY > nextMidY && $0.width < maxRuleW * 0.78
                }
                let headerCells = buildSuperHeaderRow(tokens: vRow.tokens, columns: columns, cmidRules: cmidRules)
                gridRows.append(headerCells)
                continue
            }

            // Group-label row in body (single token spanning columns, e.g. "SAST", "LLM baselines", "Ratio 1:1")
            if !isHeader && vRow.tokens.count == 1, let tok = vRow.tokens.first {
                let nearLeft = tok.bounds.minX <= columns[0].max + 6
                let nearMidRule = sortedRules.contains { abs($0.midY - vRow.maxY) < 12 || abs($0.midY - vRow.minY) < 12 }
                let spansPastCol0 = tok.bounds.maxX > columns[0].max + 2
                if nearLeft && (tok.isItalic || tok.isBold || nearMidRule || spansPastCol0) {
                    var style: InlineStyle = []
                    if tok.isBold { style.insert(.bold) }
                    if tok.isItalic { style.insert(.italic) }
                    gridRows.append([TableCell(content: [.text(tok.text, style: style)], isHeader: false, colSpan: numCols, rowSpan: 1)])
                    continue
                }
            }

            // Standard row: bucket tokens into columns
            var buckets = Array(repeating: [TableToken](), count: numCols)
            for tok in vRow.tokens {
                let colIdx = bestColumnIndex(for: tok.bounds, columns: columns)
                buckets[colIdx].append(tok)
            }

            let rowCells = buckets.map { bucket -> TableCell in
                guard !bucket.isEmpty else {
                    return TableCell(content: [], isHeader: isHeader)
                }
                let joined = bucket.map(\.text).joined(separator: " ")
                var style: InlineStyle = []
                if bucket.allSatisfy(\.isBold) { style.insert(.bold) }
                if bucket.allSatisfy(\.isItalic) { style.insert(.italic) }
                return TableCell(content: [.text(joined, style: style)], isHeader: isHeader)
            }
            gridRows.append(rowCells)
        }

        // Fallback: if multi-column table had no mid-rule and headerRowCount == 0, treat row 0 as header if >= 2 rows
        if headerRowCount == 0 && gridRows.count >= 2 && numCols >= 2 {
            let firstHasNoNumbers = !gridRows[0].contains { cell in
                let t = cell.content.displayText
                return t.range(of: #"^\d+(?:\.\d+)?$"#, options: .regularExpression) != nil
            }
            if firstHasNoNumbers {
                headerRowCount = 1
                for c in gridRows[0].indices { gridRows[0][c].isHeader = true }
            }
        }

        return (gridRows, headerRowCount)
    }

    private static func buildSingleColumnRows(
        visualRows: [TableVisualRow],
        rules: [CGRect],
        headerRowCount: Int
    ) -> (rows: [[TableCell]], headerRowCount: Int) {
        var result: [[TableCell]] = []
        var finalHeaderCount = 0

        if headerRowCount > 0 {
            let hdrText = visualRows.prefix(headerRowCount)
                .map { $0.tokens.map(\.text).joined(separator: " ") }
                .joined(separator: " ")
            result.append([TableCell(content: [.text(hdrText)], isHeader: true)])
            finalHeaderCount = 1
        }

        // Group body lines separated by horizontal rules or large vertical gaps
        var currentLines: [String] = []
        var prevRow: TableVisualRow?
        for row in visualRows.dropFirst(headerRowCount) {
            let lineText = row.tokens.map(\.text).joined(separator: " ")
            if let prev = prevRow {
                let ruleBetween = rules.contains { $0.midY < prev.minY + 1 && $0.midY > row.maxY - 1 }
                let gap = prev.minY - row.maxY
                if ruleBetween || gap > 8.0 {
                    let body = currentLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty {
                        result.append([TableCell(content: [.text(body)], isHeader: false)])
                    }
                    currentLines.removeAll()
                }
            }
            currentLines.append(lineText)
            prevRow = row
        }
        let tail = currentLines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            result.append([TableCell(content: [.text(tail)], isHeader: false)])
        }

        return (result, finalHeaderCount)
    }

    private static func clusterColumnIntervals(from tokens: [TableToken]) -> [(min: CGFloat, max: CGFloat)] {
        guard !tokens.isEmpty else { return [] }
        let sorted = tokens.sorted { $0.bounds.minX < $1.bounds.minX }
        var intervals: [(min: CGFloat, max: CGFloat)] = []
        for tok in sorted {
            let tMin = tok.bounds.minX
            let tMax = tok.bounds.maxX
            if let last = intervals.last, tMin <= last.max + 2.0 {
                intervals[intervals.count - 1] = (min(last.min, tMin), max(last.max, tMax))
            } else {
                intervals.append((tMin, tMax))
            }
        }
        return intervals
    }

    private static func bestColumnIndex(for rect: CGRect, columns: [(min: CGFloat, max: CGFloat)]) -> Int {
        var bestIdx = 0
        var bestOverlap: CGFloat = -1
        for (idx, col) in columns.enumerated() {
            let overlap = min(rect.maxX, col.max) - max(rect.minX, col.min)
            if overlap > bestOverlap {
                bestOverlap = overlap
                bestIdx = idx
            }
        }
        if bestOverlap > 0 { return bestIdx }

        // Nearest column center if zero overlap
        let mid = rect.midX
        return columns.indices.min { a, b in
            let ca = (columns[a].min + columns[a].max) * 0.5
            let cb = (columns[b].min + columns[b].max) * 0.5
            return abs(mid - ca) < abs(mid - cb)
        } ?? 0
    }

    private static func buildSuperHeaderRow(
        tokens: [TableToken],
        columns: [(min: CGFloat, max: CGFloat)],
        cmidRules: [CGRect]
    ) -> [TableCell] {
        // Map each token to a column range [cStart...cEnd]
        var placements: [(start: Int, end: Int, text: String)] = []
        for tok in tokens {
            // If a cmidrule sits right under this token, use the cmidrule's X span to determine spanned columns
            let matchedRule = cmidRules.first { rule in
                min(rule.maxX, tok.bounds.maxX) - max(rule.minX, tok.bounds.minX) > 4
            }
            let spanMinX = matchedRule?.minX ?? tok.bounds.minX
            let spanMaxX = matchedRule?.maxX ?? tok.bounds.maxX

            let overlappingCols = columns.indices.filter { idx in
                min(spanMaxX, columns[idx].max) - max(spanMinX, columns[idx].min) > 1
            }
            if let first = overlappingCols.first, let last = overlappingCols.last {
                placements.append((first, last, tok.text))
            } else {
                let c = bestColumnIndex(for: tok.bounds, columns: columns)
                placements.append((c, c, tok.text))
            }
        }

        placements.sort { $0.start < $1.start }
        var cells: [TableCell] = []
        var cursor = 0
        for p in placements {
            if p.start > cursor {
                for _ in cursor..<p.start {
                    cells.append(TableCell(content: [], isHeader: true))
                }
            }
            let start = max(p.start, cursor)
            let end = max(start, p.end)
            cells.append(TableCell(content: [.text(p.text)], isHeader: true, colSpan: end - start + 1, rowSpan: 1))
            cursor = end + 1
        }
        while cursor < columns.count {
            cells.append(TableCell(content: [], isHeader: true))
            cursor += 1
        }
        return cells
    }

    // MARK: - Table Notes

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
