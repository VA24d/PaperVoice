import Foundation

/// Tokenization, stop-word filtering, light English stemming, and explicit reference extraction for BM25 retrieval.
public enum TextTokenizer {
    public static let stopWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "been", "being", "but", "by",
        "can", "could", "did", "do", "does", "doing", "done", "during",
        "each", "else", "for", "from", "had", "has", "have", "having", "he", "her",
        "here", "hers", "him", "his", "how", "i", "if", "in", "into", "is", "it",
        "its", "just", "may", "me", "might", "more", "most", "my", "no", "nor",
        "not", "now", "of", "on", "only", "or", "other", "our", "ours", "out",
        "over", "own", "same", "she", "should", "so", "some", "such", "than",
        "that", "the", "their", "theirs", "them", "then", "there", "these", "they",
        "this", "those", "through", "to", "too", "under", "until", "up", "very",
        "was", "we", "were", "what", "when", "where", "which", "while", "who",
        "whom", "why", "will", "with", "would", "you", "your", "yours",
    ]

    /// Tokenizes text into lowercased, stop-word-filtered, lightly stemmed terms.
    public static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }

        var rawTokens: [String] = []
        var current = ""
        let scalars = Array(text.lowercased().unicodeScalars)

        for scalar in scalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else {
                if !current.isEmpty {
                    rawTokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            }
        }
        if !current.isEmpty {
            rawTokens.append(current)
        }

        var result: [String] = []
        result.reserveCapacity(rawTokens.count)
        for token in rawTokens {
            if stopWords.contains(token) { continue }
            let stemmed = stem(token)
            if !stemmed.isEmpty && !stopWords.contains(stemmed) {
                result.append(stemmed)
            }
        }
        return result
    }

    /// Normalizes a phrase into space-separated lowercased alphanumeric words without stemming or stop-word removal.
    public static func normalizedPhraseWords(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Light English suffix stemmer (symmetric for index and query terms).
    public static func stem(_ word: String) -> String {
        var w = word.lowercased()
        guard w.count > 2 else { return w }

        if w.hasSuffix("ies") && w.count > 4 {
            w = String(w.dropLast(3)) + "y"
        } else if w.hasSuffix("ied") && w.count > 4 {
            w = String(w.dropLast(3)) + "y"
        } else if w.hasSuffix("sses") && w.count > 5 {
            w = String(w.dropLast(2))
        } else if (w.hasSuffix("ches") || w.hasSuffix("shes") || w.hasSuffix("xes") || w.hasSuffix("zes")) && w.count > 4 {
            w = String(w.dropLast(2))
        } else if w.hasSuffix("s") && w.count > 3 && !w.hasSuffix("ss") && !w.hasSuffix("us") && !w.hasSuffix("is") {
            w = String(w.dropLast(1))
        }

        if w.hasSuffix("ing") && w.count >= 6 {
            let base = String(w.dropLast(3))
            w = collapseDoubledTrailingConsonant(base)
        } else if w.hasSuffix("ed") && w.count >= 5 {
            let base = String(w.dropLast(2))
            w = collapseDoubledTrailingConsonant(base)
        } else if w == "used" {
            w = "use"
        }

        if w.hasSuffix("ly") && w.count >= 5 {
            w = String(w.dropLast(2))
        }

        return w
    }

    private static func collapseDoubledTrailingConsonant(_ word: String) -> String {
        guard word.count >= 4, let last = word.last else { return word }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        guard !vowels.contains(last) else { return word }
        let dropped = word.dropLast()
        if dropped.last == last && !["l", "s", "z"].contains(last) {
            return String(dropped)
        }
        return word
    }

    /// Extracts normalized explicit reference keys from a question, e.g.:
    /// "Table 2" -> "table:2", "Equation (3)" -> "equation:3", "Section 4.1" -> "section:4.1", "Fig. 1" -> "figure:1".
    public static func parseExplicitReferences(in query: String) -> [String] {
        let specs: [(kind: String, pattern: String)] = [
            ("table", #"\b(?:tables?|tabs?\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?"#),
            ("figure", #"\b(?:figures?|figs?\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?"#),
            ("equation", #"\b(?:equations?|eqns?\.?|eq\.?)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?"#),
            ("section", #"\b(?:sections?|secs?\.?|§)\s*\(?([A-Za-z0-9]+(?:\.[A-Za-z0-9]+)*)\)?"#),
        ]

        var keys: [String] = []
        var seen: Set<String> = []
        let nsRange = NSRange(query.startIndex..<query.endIndex, in: query)

        for (kind, pattern) in specs {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            for match in regex.matches(in: query, range: nsRange) {
                guard match.numberOfRanges > 1,
                      let range = Range(match.range(at: 1), in: query) else {
                    continue
                }
                let id = query[range].lowercased()
                let key = "\(kind):\(id)"
                if seen.insert(key).inserted {
                    keys.append(key)
                }
            }
        }
        return keys
    }
}
