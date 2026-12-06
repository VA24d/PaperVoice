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

    /// How a derived word uses its stem, which picks the reading when the stem is a heteronym:
    /// "presenter" and "converter" build on the verb ("pɹizˈɛnt"), "separately" on the adjective.
    public enum StemRole: Sendable { case any, verb, adjective }

    /// Phonemes for `word` (lowercase letters) from a known stem, or nil.
    /// `lookup` returns the lexicon phonemes of a stem, or nil when the stem is unknown.
    public static func derive(_ word: String, lookup: (String) -> String?) -> String? {
        derive(word, roleLookup: { stem, _ in lookup(stem) })
    }

    /// Like `derive(_:lookup:)`, telling the lookup what role the stem plays.
    public static func derive(_ word: String, roleLookup: (String, StemRole) -> String?) -> String? {
        derive(word, depth: 0, roleLookup)
    }

    /// Derived stems may themselves be derived once ("generalizability" -> "generalizable" ->
    /// "generalize"; "outperforms" -> "outperform").
    private static func derive(_ word: String, depth: Int, _ base: (String, StemRole) -> String?) -> String? {
        func look(_ w: String, _ role: StemRole) -> String? {
            if let ph = base(w, role) { return ph }
            guard depth < 2, w.count >= 4 else { return nil }
            return derive(w, depth: depth + 1, base)
        }
        let any: (String) -> String? = { look($0, .any) }
        let verb: (String) -> String? = { look($0, .verb) }
        let adjective: (String) -> String? = { look($0, .adjective) }
        if let ph = stemS(word, any) { return ph }
        if let ph = stemEd(word, any) { return ph }
        if let ph = stemIng(word, any) { return ph }
        if let ph = stemAbility(word, verb) { return ph }
        if let ph = stemNess(word, adjective) { return ph }
        if let ph = stemMent(word, verb) { return ph }
        if let ph = stemLy(word, adjective) { return ph }
        if let ph = stemAble(word, verb) { return ph }
        if let ph = stemEst(word, adjective) { return ph }
        if let ph = stemEr(word, verb) { return ph }
        if let ph = stemPrefix(word, any) { return ph }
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

    // MARK: -er, -est, -ly, -ness, -ment, -able, -ability, prefixes
    //
    // Stress-neutral suffixes only, plus -ability/-ibility, whose stress pattern is regular.
    // Suffixes that move stress (-ity, -ic, -ation) are left to the model.

    /// "simple" + er: the syllabic l keeps its mark (Misaki: simpler = sˈɪmpᵊləɹ).
    private static func syllabic(_ ph: String) -> String {
        ph.hasSuffix("əl") ? String(ph.dropLast(2)) + "ᵊl" : ph
    }

    /// Spellings of the stem of `base` (the word minus its suffix): silent e dropped (simpl ->
    /// simple), y turned to i (easi -> easy), final consonant doubled (bigg -> big).
    private static func stemSpellings(_ base: String, silentE: Bool = true, doubled: Bool = true) -> [String] {
        var out: [String] = []
        if silentE { out.append(base + "e") }
        out.append(base)
        if base.hasSuffix("i") { out.append(String(base.dropLast()) + "y") }
        let c = Array(base)
        if doubled, c.count >= 3, c[c.count - 1] == c[c.count - 2], doubling.contains(c[c.count - 1]) {
            out.append(String(base.dropLast()))
        }
        return out.filter { $0.count >= 3 }
    }

    private static func suffixed(_ word: String, _ suffix: String, minLength: Int,
                                 _ lookup: (String) -> String?, silentE: Bool = true, doubled: Bool = true,
                                 attach: (String) -> String) -> String? {
        guard word.count >= minLength, word.hasSuffix(suffix) else { return nil }
        for stem in stemSpellings(String(word.dropLast(suffix.count)), silentE: silentE, doubled: doubled) {
            if let ph = lookup(stem) { return attach(ph) }
        }
        return nil
    }

    static func stemEr(_ word: String, _ lookup: (String) -> String?) -> String? {
        guard !word.hasSuffix("ier") || word.count > 5 else { return nil }
        return suffixed(word, "er", minLength: 5, lookup) { syllabic($0) + "əɹ" }
    }

    static func stemEst(_ word: String, _ lookup: (String) -> String?) -> String? {
        suffixed(word, "est", minLength: 6, lookup) { syllabic($0) + "ᵻst" }
    }

    static func stemNess(_ word: String, _ lookup: (String) -> String?) -> String? {
        suffixed(word, "ness", minLength: 7, lookup, silentE: false, doubled: false) { $0 + "nəs" }
    }

    static func stemMent(_ word: String, _ lookup: (String) -> String?) -> String? {
        suffixed(word, "ment", minLength: 7, lookup, doubled: false) { $0 + "mənt" }
    }

    static func stemAble(_ word: String, _ lookup: (String) -> String?) -> String? {
        guard word.count >= 7, word.hasSuffix("able") else { return nil }
        // readable < read, scalable < scale, reliable < rely. Plain stem first.
        for stem in stemSpellings(String(word.dropLast(4)), silentE: false, doubled: false)
            + [String(word.dropLast(4)) + "e"] {
            if stem.count >= 3, let ph = lookup(stem) { return ph + "əbᵊl" }
        }
        return nil
    }

    /// scalability < scalable, reproducibility < reproducible: ...əbˈɪləɾi, old primary stress
    /// demoted to secondary (Misaki: capability = kˌApəbˈɪləɾi).
    static func stemAbility(_ word: String, _ lookup: (String) -> String?) -> String? {
        guard word.count >= 9, word.hasSuffix("bility") else { return nil }
        guard let ph = lookup(String(word.dropLast(6)) + "ble") else { return nil }
        guard ph.hasSuffix("bᵊl") || ph.hasSuffix("bəl") else { return nil }
        return String(ph.dropLast(3)).replacingOccurrences(of: "ˈ", with: "ˌ") + "bˈɪləɾi"
    }

    static func stemLy(_ word: String, _ lookup: (String) -> String?) -> String? {
        let n = word.count
        guard n >= 5, word.hasSuffix("ly"), !word.hasSuffix("lly") || n >= 7 else { return nil }
        let base = String(word.dropLast(2))
        // basically < basic, easily < easy.
        if base.hasSuffix("al"), word.hasSuffix("ically") == false, let ph = lookup(base) { return ph + "li" }
        if word.hasSuffix("ically"), let ph = lookup(String(word.dropLast(4))) { return ph + "li" }
        if word.hasSuffix("ily"), let ph = lookup(String(word.dropLast(3)) + "y") {
            return (ph.hasSuffix("i") ? String(ph.dropLast()) : ph) + "ᵊli"
        }
        // simply < simple, reliably < reliable: the syllabic l gives way to the adverb ending.
        func viaLe() -> String? {
            guard base.count >= 3, let ph = lookup(base + "le"),
                  ph.hasSuffix("ᵊl") || ph.hasSuffix("əl") else { return nil }
            return String(ph.dropLast(2)) + "li"
        }
        if word.hasSuffix("bly") || word.hasSuffix("ply"), let ph = viaLe() { return ph }
        if base.count >= 3, let ph = lookup(base) { return ph + "li" }
        return viaLe()
    }

    /// Unstressed or secondary-stressed phonemes of prefixes that join a word without changing it.
    private static let prefixes: [(String, String)] = [
        ("under", "ˌʌndəɹ"), ("inter", "ˌɪntəɹ"), ("hyper", "hˌIpəɹ"), ("super", "sˌupəɹ"),
        ("cross", "kɹˌɔs"), ("multi", "mˌʌlti"), ("intra", "ˌɪntɹə"), ("fine", "fˌIn"),
        ("over", "ˌOvəɹ"), ("semi", "sˌɛmi"), ("self", "sˌɛlf"), ("post", "pˌOst"), ("meta", "mˌɛɾə"),
        ("anti", "ˌænti"), ("out", "ˌWt"), ("non", "nˌɑn"), ("sub", "sˌʌb"), ("pre", "pɹˌi"),
        ("mis", "mˌɪs"), ("un", "ˌʌn"), ("re", "ɹˌi"), ("co", "kˌO"),
    ]

    /// pretrained < pre + trained, outperforms < out + performs: prefix phonemes, then the rest.
    static func stemPrefix(_ word: String, _ lookup: (String) -> String?) -> String? {
        for (prefix, ph) in prefixes where word.hasPrefix(prefix) && word.count - prefix.count >= 4 {
            if let rest = lookup(String(word.dropFirst(prefix.count))), rest.contains("ˈ") { return ph + rest }
        }
        return nil
    }
}
