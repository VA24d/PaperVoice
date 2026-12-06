import CoreGraphics
import Foundation

/// Removes page furniture (running headers/footers, lone page numbers, rotated arXiv stamps, margin line numbers).
enum FurnitureFilter {
    static func filter(pages: [ExtractedPage]) -> (pages: [ExtractedPage], extractedArxivID: String?) {
        let pageCount = pages.count
        var detectedArxivID: String?

        // 1. Collect normalized top & bottom band texts across pages to find repeating headers/footers
        var topSignatures: [String: Set<Int>] = [:]
        var bottomSignatures: [String: Set<Int>] = [:]

        for page in pages {
            let h = max(page.pageBounds.height, 1)
            for line in page.lines where !line.isRotated {
                let relY = line.midY / h
                let norm = normalizeForRepetition(line.text)
                guard !norm.isEmpty else { continue }
                if relY >= 0.89 {
                    topSignatures[norm, default: []].insert(page.pageIndex)
                } else if relY <= 0.085 {
                    bottomSignatures[norm, default: []].insert(page.pageIndex)
                }
            }
        }

        // Threshold: >= 35% of pages (catches alternating even/odd headers at ~45% and uniform headers at >=40%)
        // For short 2-3 page docs, require >= 2 pages.
        let minRepeatPages = pageCount <= 3 ? 2 : max(2, Int(ceil(Double(pageCount) * 0.35)))
        let repeatingTop = fuzzyRepeatingSet(signatures: topSignatures, minPages: minRepeatPages)
        let repeatingBottom = fuzzyRepeatingSet(signatures: bottomSignatures, minPages: minRepeatPages)

        // 1b. Books: chapter-title running headers repeat only within one chapter, far below the 35% threshold.
        // A short line in the header/footer band that recurs on several pages, always in the same small
        // size, is furniture. The chapter opener (same words, larger size) is kept.
        let bandRepeats = shortBandRepeats(pages: pages)

        // 2. Filter each page
        let filteredPages = pages.map { page -> ExtractedPage in
            let w = max(page.pageBounds.width, 1)
            let h = max(page.pageBounds.height, 1)
            let marginLineNumbers = detectMarginLineNumberIDs(lines: page.lines, pageWidth: w)

            let kept = page.lines.filter { line in
                let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { return false }

                // Capture arXiv ID from stamps before dropping
                if detectedArxivID == nil, let aid = parseArxivStamp(trimmed) {
                    detectedArxivID = aid
                }

                // A. Rotated / vertical margin text (e.g., "arXiv:2504.04699v2 [cs.SE] 7 Aug 2025")
                if line.isRotated {
                    return false
                }
                if parseArxivStamp(trimmed) != nil && (line.minX < 0.14 * w || line.maxX > 0.86 * w || line.midY / h > 0.89 || line.midY / h < 0.09) {
                    return false
                }

                // B. Margin line numbers
                if marginLineNumbers.contains(line.id) {
                    return false
                }

                let relY = line.midY / h

                // C. Lone page numbers in top/bottom bands
                if (relY >= 0.88 || relY <= 0.10) && isLonePageNumber(trimmed) {
                    return false
                }

                // D. Repeating top/bottom band headers & footers
                let norm = normalizeForRepetition(trimmed)
                if relY >= 0.89 && repeatingTop.contains(norm) {
                    return false
                }
                if relY <= 0.085 && repeatingBottom.contains(norm) {
                    return false
                }
                if relY >= 0.89 || relY <= 0.085, let size = bandRepeats[norm], line.fontSize <= size + 0.6 {
                    return false
                }

                return true
            }

            var copy = page
            copy.lines = kept
            return copy
        }

        return (filteredPages, detectedArxivID)
    }

    /// Normalized short band lines that recur on >= 4 pages (of a long document), with the largest font
    /// size that still counts as the running header (the median size of its occurrences).
    private static func shortBandRepeats(pages: [ExtractedPage]) -> [String: CGFloat] {
        guard pages.count >= 30 else { return [:] }
        var sizes: [String: [(page: Int, size: CGFloat)]] = [:]
        for page in pages {
            let h = max(page.pageBounds.height, 1)
            for line in page.lines where !line.isRotated {
                let relY = line.midY / h
                guard relY >= 0.89 || relY <= 0.085 else { continue }
                let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.split(separator: " ").count <= 10, !isLonePageNumber(trimmed) else { continue }
                let norm = normalizeForRepetition(trimmed)
                guard norm.count >= 4, norm.contains(where: \.isLetter) else { continue }
                sizes[norm, default: []].append((page.pageIndex, line.fontSize))
            }
        }
        var result: [String: CGFloat] = [:]
        for (norm, occ) in sizes where Set(occ.map(\.page)).count >= 4 {
            let sorted = occ.map(\.size).sorted()
            result[norm] = sorted[sorted.count / 2]
        }
        return result
    }

    static func parseArxivStamp(_ text: String) -> String? {
        let pattern = #"arXiv:\s*(\d{4}\.\d{4,5})(?:v\d+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    static func isLonePageNumber(_ text: String) -> Bool {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.range(of: #"^(?:page\s*)?\d{1,4}(?:\s*(?:of|/)\s*\d{1,4})?$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // Lowercase Roman page numbers (i..xxix)
        if cleaned.count <= 5 && cleaned.range(of: #"^[ivxlcdm]+$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func normalizeForRepetition(_ text: String) -> String {
        var s = text.lowercased()
        s = s.replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private static func fuzzyRepeatingSet(signatures: [String: Set<Int>], minPages: Int) -> Set<String> {
        var result = Set<String>()
        let keys = Array(signatures.keys)

        for key in keys {
            guard !key.isEmpty else { continue }
            var pages = signatures[key] ?? []
            if pages.count >= minPages {
                result.insert(key)
                continue
            }
            // Fuzzy merge near-identical headers (e.g., slight OCR/truncation or page-number side flip)
            for other in keys where other != key {
                if isSimilarHeader(key, other) {
                    pages.formUnion(signatures[other] ?? [])
                }
            }
            if pages.count >= minPages {
                result.insert(key)
            }
        }
        return result
    }

    private static func isSimilarHeader(_ a: String, _ b: String) -> Bool {
        guard a.count >= 6 && b.count >= 6 else { return a == b }
        if a == b { return true }
        let minLen = min(a.count, b.count)
        let maxLen = max(a.count, b.count)
        if Double(minLen) / Double(maxLen) < 0.75 { return false }
        let setA = Set(a.split(separator: " "))
        let setB = Set(b.split(separator: " "))
        guard !setA.isEmpty && !setB.isEmpty else { return false }
        let overlap = setA.intersection(setB).count
        return Double(overlap) / Double(max(setA.count, setB.count)) >= 0.8
    }

    private static func detectMarginLineNumberIDs(lines: [ExtractedLine], pageWidth: CGFloat) -> Set<Int> {
        var leftCandidates: [ExtractedLine] = []
        var midCandidates: [ExtractedLine] = []

        for line in lines {
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.range(of: #"^\d{1,4}$"#, options: .regularExpression) != nil,
                  line.bounds.width < 32 else { continue }
            if line.minX < pageWidth * 0.11 {
                leftCandidates.append(line)
            } else if abs(line.midX - pageWidth * 0.5) < pageWidth * 0.045 {
                midCandidates.append(line)
            }
        }

        var removeIDs = Set<Int>()
        if leftCandidates.count >= 5 {
            for l in leftCandidates { removeIDs.insert(l.id) }
        }
        if midCandidates.count >= 5 {
            for l in midCandidates { removeIDs.insert(l.id) }
        }
        return removeIDs
    }
}
