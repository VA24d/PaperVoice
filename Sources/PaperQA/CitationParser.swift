import Foundation

public enum AnswerSegment: Sendable, Hashable {
    case text(String)
    case citation(number: Int, source: CitationSource)
}

/// Parses inline bracket citations (`[1]`, `[1, 2]`, `[1][2]`) in model answers back to `CitationSource`s.
public enum CitationParser {
    private static let bracketRegex = try! NSRegularExpression(
        pattern: #"\[(\s*\d+(?:\s*[,;]\s*\d+)*\s*)\]"#
    )

    /// Returns unique cited `CitationSource`s in order of first appearance in `answer`.
    public static func extractCitations(from answer: String, sources: [CitationSource]) -> [CitationSource] {
        var result: [CitationSource] = []
        var seen: Set<Int> = []
        for segment in parseSegments(in: answer, sources: sources) {
            if case .citation(let number, let source) = segment, seen.insert(number).inserted {
                result.append(source)
            }
        }
        return result
    }

    /// Splits `answer` into plain-text runs and valid `.citation(number, source)` chips.
    public static func parseSegments(in answer: String, sources: [CitationSource]) -> [AnswerSegment] {
        guard !answer.isEmpty, !sources.isEmpty else {
            return answer.isEmpty ? [] : [.text(answer)]
        }

        let byIndex = Dictionary(uniqueKeysWithValues: sources.map { ($0.index, $0) })
        let ns = answer as NSString
        let matches = bracketRegex.matches(in: answer, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return [.text(answer)]
        }

        var segments: [AnswerSegment] = []
        var cursor = 0

        for match in matches {
            let inner = ns.substring(with: match.range(at: 1))
            let numbers = inner
                .split(whereSeparator: { $0 == "," || $0 == ";" })
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }

            let resolved = numbers.compactMap { num -> (Int, CitationSource)? in
                guard let src = byIndex[num] else { return nil }
                return (num, src)
            }

            // Only treat as citation if non-empty and all bracketed numbers map to real excerpt indices.
            guard !numbers.isEmpty, resolved.count == numbers.count else {
                continue
            }

            let matchStart = match.range.location
            if matchStart > cursor {
                let textRun = ns.substring(with: NSRange(location: cursor, length: matchStart - cursor))
                appendText(textRun, to: &segments)
            }

            for (idx, pair) in resolved.enumerated() {
                if idx > 0 {
                    appendText(" ", to: &segments)
                }
                segments.append(.citation(number: pair.0, source: pair.1))
            }

            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            let tail = ns.substring(from: cursor)
            appendText(tail, to: &segments)
        }

        return segments
    }

    /// Removes valid inline citation markers `[n]` / `[1, 2]` and markdown emphasis so TTS reads cleanly.
    public static func stripCitationsForSpeech(_ answer: String, sourceCount: Int) -> String {
        guard !answer.isEmpty else { return "" }
        let ns = answer as NSString
        let matches = bracketRegex.matches(in: answer, range: NSRange(location: 0, length: ns.length))

        var out = answer
        for match in matches.reversed() {
            let inner = ns.substring(with: match.range(at: 1))
            let numbers = inner
                .split(whereSeparator: { $0 == "," || $0 == ";" })
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let allValid = !numbers.isEmpty && numbers.allSatisfy { $0 >= 1 && $0 <= sourceCount }
            if allValid, let swiftRange = Range(match.range, in: out) {
                out.replaceSubrange(swiftRange, with: "")
            }
        }

        out = out.replacingOccurrences(of: #"\*{1,2}|`+"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+([.,;:!?])"#, with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func appendText(_ text: String, to segments: inout [AnswerSegment]) {
        guard !text.isEmpty else { return }
        if case .text(let existing) = segments.last {
            segments[segments.count - 1] = .text(existing + text)
        } else {
            segments.append(.text(text))
        }
    }
}
