import Foundation

/// Speaks spelled abbreviations as one quick word ("LLM" like "el-el-EM") instead of three
/// separately stressed letters ("L. L. M."), which is how Kokoro reads "L L M" by default.
///
/// `join` turns letter runs in the text ("L L Ms", "GPT") into single tokens, and `phonemes`
/// builds each token's pronunciation from the letters' own phonemes, keeping the main stress
/// on the last letter only. The engine registers those as custom lexicon entries.
public enum AcronymPhonemes {
    /// Stress pattern for the letters before the last one.
    public enum Style: Sendable { case secondaryOnFirst, secondaryOnAll }

    public struct Token: Sendable, Equatable {
        public var letters: [Character]
        public var plural: Bool
    }

    private static let spacedRun = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9'])((?:[A-Z] ){1,7}[A-Z])(s)?(?![A-Za-z0-9])"#)
    private static let capsToken = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9'])([A-Z]{2,8})(s)?(?![A-Za-z0-9])"#)
    private static let romanNumerals: Set<String> = ["II", "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII"]

    /// Returns the text with letter runs joined ("L L Ms" -> "LLMs") and the tokens to register.
    public static func join(_ text: String) -> (text: String, tokens: [String: Token]) {
        var tokens: [String: Token] = [:]
        let ns = NSMutableString(string: text)
        for m in spacedRun.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let letters = Array(ns.substring(with: m.range(at: 1)).replacingOccurrences(of: " ", with: ""))
            let plural = m.range(at: 2).location != NSNotFound
            let token = String(letters) + (plural ? "s" : "")
            tokens[token] = Token(letters: letters, plural: plural)
            ns.replaceCharacters(in: m.range, with: token)
        }
        let joined = ns as String
        let ns2 = joined as NSString
        for m in capsToken.matches(in: joined, range: NSRange(location: 0, length: ns2.length)) {
            let word = ns2.substring(with: m.range(at: 1))
            guard !romanNumerals.contains(word) else { continue }
            let plural = m.range(at: 2).location != NSNotFound
            tokens[word + (plural ? "s" : "")] = Token(letters: Array(word), plural: plural)
        }
        return (joined, tokens)
    }

    private static let vowels = Set("aeiouæɑɒɔəɛɜɪʊʌAIOWYᵊ")

    private static func startsWithVowel(_ p: String) -> Bool {
        p.first(where: { $0 != "ˈ" && $0 != "ˌ" }).map { vowels.contains($0) } ?? false
    }

    private static func endsWithVowel(_ p: String?) -> Bool {
        p?.last.map { vowels.contains($0) } ?? false
    }

    /// Phonemes for a letter run, from each letter's own phonemes (e.g. "ˈɛl", "ʤˈi").
    public static func phonemes(for token: Token, letterPhonemes: [Character: String],
                                style: Style = .secondaryOnFirst) -> String? {
        var parts: [String] = []
        for (i, letter) in token.letters.enumerated() {
            guard let raw = letterPhonemes[letter] else { return nil }
            let p = raw.replacingOccurrences(of: " ", with: "")
            if i == token.letters.count - 1 {
                parts.append(p)
            } else if i == 0 || style == .secondaryOnAll || (startsWithVowel(p) && endsWithVowel(parts.last)) {
                // Two vowel sounds in a row ("A I" in RLAIF) would blur together unstressed.
                parts.append(p.replacingOccurrences(of: "ˈ", with: "ˌ"))
            } else {
                parts.append(p.replacingOccurrences(of: "ˈ", with: "").replacingOccurrences(of: "ˌ", with: ""))
            }
        }
        var out = parts.joined()
        if token.plural { out += (token.letters.last == "S" || token.letters.last == "X") ? "ɪz" : "z" }
        return out
    }
}
