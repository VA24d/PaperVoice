import Foundation

/// Decides whether "read" is past tense or past participle (rɛd) rather than present (ɹid).
/// NLTagger does not give tense, so this uses context rules. Present is the default: it applies
/// unless a clear cue says otherwise.
enum TenseCues {
    private static let perfectOrPassive: Set<String> = [
        "have", "has", "had", "was", "were", "been", "being", "be", "is", "are", "am", "get", "gets", "got",
        "haven't", "hasn't", "hadn't", "wasn't", "weren't", "isn't", "aren't",
    ]
    private static let presentCues: Set<String> = [
        "to", "will", "would", "can", "could", "may", "might", "must", "shall", "should", "do", "does", "did",
        "let", "lets", "please", "cannot", "can't", "won't", "don't", "doesn't", "didn't", "couldn't",
        "shouldn't", "wouldn't", "who", "that", "which", "if", "when",
    ]
    private static let adverbs: Set<String> = [
        "already", "also", "often", "widely", "commonly", "frequently", "previously", "recently", "never",
        "ever", "just", "still", "not", "rarely", "carefully", "thoroughly", "closely", "newly", "first",
    ]
    private static let subjectPronouns: Set<String> = ["i", "we", "you", "they"]
    private static let singularSubjects: Set<String> = ["he", "she", "it"]
    private static let inversionSubjects: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "anyone", "everyone", "someone", "one", "people",
    ]
    private static let timeCues: Set<String> = [
        "yesterday", "ago", "earlier", "previously", "formerly", "last", "recently", "already", "before",
        "once", "afterwards", "afterward",
    ]
    private static let habitCues: Set<String> = [
        "often", "usually", "always", "typically", "generally", "sometimes", "frequently", "every", "each",
        "daily", "regularly",
    ]
    private static let irregularPast: Set<String> = [
        "was", "were", "had", "did", "said", "went", "took", "made", "found", "saw", "wrote", "ran", "gave",
        "got", "came", "thought", "began", "knew", "told", "heard", "felt", "left", "met", "sat", "stood",
        "wanted", "used",
    ]
    private static let notPast: Set<String> = [
        "hundred", "kindred", "sacred", "naked", "wicked", "beloved", "indeed", "embed", "speed", "need",
        "feed", "seed", "breed", "proceed", "exceed", "succeed", "bleed",
    ]

    private static func looksPast(_ w: String) -> Bool {
        if irregularPast.contains(w) { return true }
        return w.count >= 5 && w.hasSuffix("ed") && !w.hasSuffix("eed") && !notPast.contains(w)
    }

    /// - Parameters:
    ///   - words: lowercase words of the text, in order.
    ///   - index: position of the "read" in question.
    ///   - clauseStart: for each word, the index of the first word of its clause (clauses end at
    ///     punctuation).
    static func readIsPast(words: [String], index: Int, clauseStart: [Int]) -> Bool {
        let start = clauseStart[index]
        // Nearest earlier words in the clause, skipping adverbs ("has already read").
        var back: [String] = []
        var j = index - 1
        var skipped = 0
        while j >= start, back.count < 2 {
            let w = words[j]
            if adverbs.contains(w) || (w.count > 4 && w.hasSuffix("ly") && skipped < 2) {
                skipped += 1
            } else {
                back.append(w)
            }
            j -= 1
        }
        let q = back.first
        let r = back.count > 1 ? back[1] : nil
        let next = index + 1 < words.count && clauseStart[index + 1] == start ? words[index + 1] : nil

        if let q {
            // "opened the file and read the header": follows an earlier past verb in the clause.
            if ["and", "or", "but", "then"].contains(q) { return words[start..<index].contains(where: looksPast) }
            if perfectOrPassive.contains(q) || q.hasSuffix("'ve") { return true }
            if presentCues.contains(q) { return false }
            if inversionSubjects.contains(q), let r {
                if ["have", "has", "had", "haven't", "hasn't", "hadn't"].contains(r) { return true }
                if ["do", "does", "did"].contains(r) { return false }
            }
            if singularSubjects.contains(q) { return true }
            if subjectPronouns.contains(q) {
                let clause = words[start..<(index + 1 < words.count && clauseStart[index + 1] == start
                                              ? clauseEnd(clauseStart, from: index) : index + 1)]
                if clause.contains(where: { habitCues.contains($0) }) { return false }
                if clause.contains(where: { timeCues.contains($0) }) { return true }
                return words[start..<index].contains(where: looksPast)
            }
        }
        // "texts read by many", "widely read".
        if next == "by" { return true }
        return false
    }

    private static func clauseEnd(_ clauseStart: [Int], from index: Int) -> Int {
        var e = index + 1
        while e < clauseStart.count, clauseStart[e] == clauseStart[index] { e += 1 }
        return e
    }
}
