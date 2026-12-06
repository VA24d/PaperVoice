import Foundation

/// Derives phonemes for inflected words that are missing from Kokoro's lexicon, from a stem that
/// is in it. Port of Misaki's `Lexicon.stem_s`, `stem_ed` and `stem_ing` (hexgrad/misaki,
/// misaki/en.py, Apache-2.0), plus two cases Misaki leaves to its neural fallback: `-ied` and a
/// doubled final consonant before `-ed` (stopped, studied).
///
/// FluidAudio's English front end has no suffix rules, so "capabilities" would otherwise go to the
/// BART guesser even though "capability" is known.
public enum SuffixMorphology {
    private static let usTaus = Set("AIOWYiuæɑəɛɪɹʊʌ")
    private static let voicelessS = Set("ptkfθ")
    private static let sibilants = Set("szʃʒʧʤ")
    private static let voicelessEd = Set("pkfθʃsʧ")
    private static let doubling = Set("bcdgklmnprstvxz")

    /// Phonemes for `word` (lowercase letters) from a known stem, or nil.
    /// `lookup` returns the lexicon phonemes of a stem, or nil when the stem is unknown.
    public static func derive(_ word: String, lookup: (String) -> String?) -> String? {
        if let ph = stemS(word, lookup) { return ph }
        if let ph = stemEd(word, lookup) { return ph }
        if let ph = stemIng(word, lookup) { return ph }
        return nil
    }

    // MARK: -s

    static func addS(_ stem: String) -> String? {
        guard let last = stem.last else { return nil }
        if voicelessS.contains(last) { return stem + "s" }
        if sibilants.contains(last) { return stem + "ᵻz" }
        return stem + "z"
    }

    static func stemS(_ word: String, _ lookup: (String) -> String?) -> String? {
        let n = word.count
        guard n >= 3, word.hasSuffix("s") else { return nil }
        let stem: String
        if !word.hasSuffix("ss"), let ph = lookup(String(word.dropLast(1))) {
            stem = ph
        } else if n > 4, word.hasSuffix("es"), !word.hasSuffix("ies"), let ph = lookup(String(word.dropLast(2))) {
            stem = ph
        } else if n > 4, word.hasSuffix("ies"), let ph = lookup(String(word.dropLast(3)) + "y") {
            stem = ph
        } else {
            return nil
        }
        return addS(stem)
    }

    // MARK: -ed

    static func addEd(_ stem: String) -> String? {
        let chars = Array(stem)
        guard let last = chars.last else { return nil }
        if voicelessEd.contains(last) { return stem + "t" }
        if last == "d" { return stem + "ᵻd" }
        if last != "t" { return stem + "d" }
        if chars.count < 2 { return stem + "ɪd" }
        if usTaus.contains(chars[chars.count - 2]) { return String(chars.dropLast()) + "ɾᵻd" }
        return stem + "ᵻd"
    }

    static func stemEd(_ word: String, _ lookup: (String) -> String?) -> String? {
        let n = word.count
        guard n >= 4, word.hasSuffix("d") else { return nil }
        if !word.hasSuffix("dd"), let ph = lookup(String(word.dropLast(1))) {
            return addEd(ph)
        }
        if n > 4, word.hasSuffix("ed"), !word.hasSuffix("eed"), let ph = lookup(String(word.dropLast(2))) {
            return addEd(ph)
        }
        // Beyond Misaki: studied -> study, stopped -> stop.
        if n > 4, word.hasSuffix("ied"), let ph = lookup(String(word.dropLast(3)) + "y") {
            return addEd(ph)
        }
        let chars = Array(word)
        if n > 5, word.hasSuffix("ed"), chars[n - 3] == chars[n - 4], doubling.contains(chars[n - 3]),
           let ph = lookup(String(chars[0..<(n - 3)])) {
            return addEd(ph)
        }
        return nil
    }

    // MARK: -ing

    static func addIng(_ stem: String) -> String? {
        let chars = Array(stem)
        guard !chars.isEmpty else { return nil }
        if chars.count > 1, chars[chars.count - 1] == "t", usTaus.contains(chars[chars.count - 2]) {
            return String(chars.dropLast()) + "ɾɪŋ"
        }
        return stem + "ɪŋ"
    }

    static func stemIng(_ word: String, _ lookup: (String) -> String?) -> String? {
        let n = word.count
        guard n >= 5, word.hasSuffix("ing") else { return nil }
        let chars = Array(word)
        let base = String(chars[0..<(n - 3)])
        if n > 5, let ph = lookup(base) { return addIng(ph) }
        if let ph = lookup(base + "e") { return addIng(ph) }
        if n > 5, (doubling.contains(chars[n - 4]) && chars[n - 4] == chars[n - 5]) || word.hasSuffix("cking"),
           let ph = lookup(String(chars[0..<(n - 4)])) {
            return addIng(ph)
        }
        return nil
    }
}
