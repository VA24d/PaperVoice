import Foundation

/// Splits input text at sentence and clause boundaries so each chunk stays
/// within the neural TTS token budget without ever breaking a word.
enum TextChunker {

    private static let sentenceEndings: Set<Character> = [".", "!", "?", "…"]
    private static let clausePunctuation: Set<Character> = [";", ":", ",", "—", "–", ")"]
    private static let closingWrappers: Set<Character> = ["\"", "'", "”", "’", ")", "]"]

    static func split(_ text: String, maxCharacters: Int = 320) -> [String] {
        precondition(maxCharacters > 0, "maxCharacters must be positive")

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let chars = Array(trimmed)
        let count = chars.count
        if count <= maxCharacters {
            return [trimmed]
        }

        var chunks: [String] = []
        var start = 0

        while start < count {
            while start < count, chars[start].isWhitespace {
                start += 1
            }
            guard start < count else { break }

            if count - start <= maxCharacters {
                let tail = String(chars[start..<count]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    chunks.append(tail)
                }
                break
            }

            let windowEnd = start + maxCharacters
            let splitIndex = findSplitIndex(in: chars, start: start, windowEnd: windowEnd)
            let chunk = String(chars[start..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty {
                chunks.append(chunk)
            }
            start = splitIndex
        }

        return chunks
    }

    private static func findSplitIndex(in chars: [Character], start: Int, windowEnd: Int) -> Int {
        let count = chars.count
        // Prefer sentence or clause breaks in the latter 75% of the window when available.
        let preferredFloor = start + max(1, (windowEnd - start) / 4)

        var bestSentenceBreak: Int?
        var anySentenceBreak: Int?
        var bestClauseBreak: Int?
        var anyClauseBreak: Int?
        var latestWhitespace: Int?

        for i in stride(from: windowEnd, through: start + 1, by: -1) {
            let prev = chars[i - 1]
            let atBoundary = (i == count) || chars[i].isWhitespace

            if atBoundary {
                if latestWhitespace == nil, prev.isWhitespace {
                    latestWhitespace = i
                }

                let meaningfulPrev = effectivePunctuation(in: chars, before: i, start: start)
                if let punct = meaningfulPrev {
                    if sentenceEndings.contains(punct) {
                        if anySentenceBreak == nil { anySentenceBreak = i }
                        if i >= preferredFloor, bestSentenceBreak == nil { bestSentenceBreak = i }
                    } else if clausePunctuation.contains(punct) {
                        if anyClauseBreak == nil { anyClauseBreak = i }
                        if i >= preferredFloor, bestClauseBreak == nil { bestClauseBreak = i }
                    }
                }

                if latestWhitespace == nil, !prev.isWhitespace {
                    latestWhitespace = i
                }
            } else if prev.isWhitespace, latestWhitespace == nil {
                latestWhitespace = i
            }
        }

        if let idx = bestSentenceBreak { return idx }
        if let idx = bestClauseBreak { return idx }
        if let idx = anySentenceBreak { return idx }
        if let idx = anyClauseBreak { return idx }
        if let idx = latestWhitespace { return idx }

        // Single token longer than the window: advance to next whitespace so words are never split.
        var cursor = windowEnd
        while cursor < count, !chars[cursor].isWhitespace {
            cursor += 1
        }
        return cursor
    }

    private static func effectivePunctuation(in chars: [Character], before index: Int, start: Int) -> Character? {
        var pos = index - 1
        while pos > start, closingWrappers.contains(chars[pos]), !clausePunctuation.contains(chars[pos]) {
            pos -= 1
        }
        guard pos >= start else { return nil }
        let ch = chars[pos]
        if sentenceEndings.contains(ch) || clausePunctuation.contains(ch) {
            return ch
        }
        return nil
    }
}
