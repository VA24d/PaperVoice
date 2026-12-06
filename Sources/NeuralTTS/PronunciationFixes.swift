import Foundation
import NaturalLanguage

/// Misaki's pronunciation lexicon as FluidAudio ships it (`kokoro/us_lexicon_cache.json`), kept as
/// one phoneme string per word. Used to derive inflected forms; see `SuffixMorphology`.
struct MisakiLexicon: Sendable {
    private let lower: [String: String]

    static let empty = MisakiLexicon(lower: [:])

    var isEmpty: Bool { lower.isEmpty }

    init(lower: [String: String]) { self.lower = lower }

    /// Loads the cache file, or `.empty` when it is missing or malformed. Streams the bytes of the
    /// `"lower"` object (`{"word":["k","ˈ",...],...}`) instead of building a JSON tree, which
    /// would cost ~80 MB while parsing. Keeps only plain a-z words: the only stems the suffix
    /// rules look up.
    static func load(from url: URL) -> MisakiLexicon {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .empty }
        var out = [String: String](minimumCapacity: 180_000)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            var i = 0
            // Find the "lower" key, then the object's opening brace.
            let key = Array("\"lower\"".utf8)
            outer: while i + key.count < n {
                if b[i] == 0x22, (0..<key.count).allSatisfy({ b[i + $0] == key[$0] }) { i += key.count; break outer }
                i += 1
            }
            while i < n, b[i] != 0x7B { i += 1 }  // {
            i += 1
            @inline(__always) func readString() -> (start: Int, end: Int)? {
                while i < n, b[i] != 0x22, b[i] != 0x7D, b[i] != 0x5D { i += 1 }
                guard i < n, b[i] == 0x22 else { return nil }
                i += 1
                let start = i
                while i < n, b[i] != 0x22 {
                    if b[i] == 0x5C { i += 1 }  // skip escaped char
                    i += 1
                }
                let end = i
                i += 1
                return (start, end)
            }
            while let k = readString() {
                // Value: "[" strings "]"
                while i < n, b[i] != 0x5B { i += 1 }
                i += 1
                var symbols: [UInt8] = []
                var escaped = false
                while let sym = readString() {
                    if b[sym.start..<sym.end].contains(0x5C) { escaped = true }
                    symbols.append(contentsOf: b[sym.start..<sym.end])
                    // Stop at the array's closing bracket.
                    var j = i
                    while j < n, b[j] == 0x20 || b[j] == 0x0A { j += 1 }
                    if j < n, b[j] == 0x5D { i = j + 1; break }
                }
                if !escaped, (k.start..<k.end).allSatisfy({ b[$0] >= 97 && b[$0] <= 122 }) {
                    out[String(decoding: b[k.start..<k.end], as: UTF8.self)] = String(decoding: symbols, as: UTF8.self)
                }
                // After the value: "," or "}" (end of the lower object).
                while i < n, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x2C { i += 1 }
                if i < n, b[i] == 0x7D { break }
            }
        }
        return MisakiLexicon(lower: out)
    }

    /// Phonemes for a lowercase word, or nil when the lexicon lacks it.
    func phonemes(for word: String) -> String? { lower[word] }
}

/// Words Misaki pronounces differently by part of speech (conduct, present, record, ...), from
/// Misaki's `us_gold.json`: those entries whose value is a part-of-speech dict. FluidAudio's cache
/// kept only the default reading, so the verb "we conduct" got the noun stress.
public struct Heteronyms: Sendable {
    /// word -> variant code (D default, V verb, N noun, A adjective, R adverb) -> phonemes.
    let table: [String: [String: String]]

    public static let bundled: Heteronyms = {
        guard let url = Bundle.module.url(forResource: "heteronyms", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: [String: String]].self, from: data)
        else { return Heteronyms(table: [:]) }
        return Heteronyms(table: table)
    }()

    public init(table: [String: [String: String]]) { self.table = table }

    public func contains(_ word: String) -> Bool { table[word] != nil }

    static func code(for tag: NLTag?) -> String? {
        switch tag {
        case .verb: return "V"
        case .noun: return "N"
        case .adjective: return "A"
        case .adverb: return "R"
        default: return nil
        }
    }

    /// The reading for `word` used as `tag`, falling back to the default reading like Misaki.
    public func phonemes(for word: String, tag: NLTag?) -> String? {
        guard let variants = table[word] else { return nil }
        if let code = Self.code(for: tag), let ph = variants[code] { return ph }
        return variants["D"]
    }

    /// True when `tag` selects a reading other than the lexicon default.
    func differsFromDefault(_ word: String, tag: NLTag?) -> Bool {
        guard let variants = table[word], let ph = phonemes(for: word, tag: tag) else { return false }
        return ph != variants["D"]
    }
}

/// Rewrites text before it reaches Kokoro's front end so that heteronyms get the reading their
/// part of speech calls for, and inflected words missing from the lexicon get a derived reading.
///
/// Changed words become private letters-only tokens (`conductqvxv`) registered in FluidAudio's
/// custom lexicon, which is consulted before anything else. The rewritten text is for synthesis
/// only; the displayed text is untouched.
public enum PronunciationFixes {
    public static let tokenMarker = "qvx"

    public struct Output: Sendable, Equatable {
        public var text: String
        /// Custom lexicon entries to register (lowercase key -> phonemes).
        public var entries: [String: String]
    }

    private static let verbCues: Set<String> = [
        "i", "we", "you", "they", "to", "will", "would", "can", "could", "may", "might", "must",
        "shall", "should", "not", "also", "then", "often", "can't", "cannot",
    ]
    private static let wordPattern = try! NSRegularExpression(pattern: #"[A-Za-z]+(?:['’][A-Za-z]+)*"#)

    /// - Parameters:
    ///   - lookup: lexicon phonemes for a lowercase word, nil when unknown. Nil for everything
    ///     disables derivation (lexicon not loaded).
    ///   - existing: entries already registered, so repeats are not re-derived.
    public static func rewrite(
        _ text: String,
        heteronyms: Heteronyms,
        lookup: (String) -> String?,
        canDerive: Bool,
        existing: [String: String] = [:]
    ) -> Output {
        let ns = text as NSString
        let matches = wordPattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return Output(text: text, entries: [:]) }

        struct Edit { var range: NSRange; var replacement: String }
        struct Pending { var range: NSRange; var base: String; var suffix: String; var derived: String?; var verbCue: Bool; var pastRead: Bool }
        var pending: [Pending] = []
        var entries: [String: String] = [:]
        var edits: [Edit] = []

        // Lowercase words and clause starts (clauses end at punctuation), for tense cues.
        var lowers: [String] = []
        var clauseStart: [Int] = []
        do {
            var prevEnd: Int?
            for (k, m) in matches.enumerated() {
                var newClause = k == 0
                if let e = prevEnd, !newClause {
                    let gap = ns.substring(with: NSRange(location: e, length: m.range.location - e))
                    newClause = gap.contains { !" \t-\"'“”‘’".contains($0) }
                }
                lowers.append(ns.substring(with: m.range).lowercased())
                clauseStart.append(newClause ? k : clauseStart[k - 1])
                prevEnd = m.range.location + m.range.length
            }
        }

        var previous: NSRange?
        for (wordIndex, m) in matches.enumerated() {
            defer { previous = m.range }
            // A subject pronoun, modal or "to" right before the word makes it a verb, which
            // NLTagger misses without more context ("We present results" reads as an adjective).
            var cue = false
            if let prev = previous, prev.location + prev.length < m.range.location,
               ns.substring(with: NSRange(location: prev.location + prev.length,
                                          length: m.range.location - prev.location - prev.length))
                .allSatisfy({ $0 == " " }) {
                cue = verbCues.contains(ns.substring(with: prev).lowercased())
            }
            let raw = ns.substring(with: m.range)
            guard raw.count > 2 else { continue }
            // Possessive: rewrite the stem only and leave "'s" for FluidAudio's possessive rule.
            var base = raw
            var suffix = ""
            for tail in ["'s", "’s", "'S", "’S"] where raw.hasSuffix(tail) {
                base = String(raw.dropLast(tail.count)); suffix = tail; break
            }
            guard !base.contains("'"), !base.contains("’") else { continue }
            // Plain lowercase or Capitalised only; skip ACRONYMS and mixed case (iPhone).
            let lowered = base.lowercased()
            guard base == lowered || base == lowered.prefix(1).uppercased() + lowered.dropFirst() else { continue }
            if heteronyms.contains(lowered) {
                let past = lowered == "read"
                    && TenseCues.readIsPast(words: lowers, index: wordIndex, clauseStart: clauseStart)
                pending.append(Pending(range: m.range, base: lowered, suffix: suffix, derived: nil, verbCue: cue,
                                       pastRead: past))
            } else if canDerive, existing[lowered] == nil, entries[lowered] == nil, lookup(lowered) == nil {
                pending.append(Pending(range: m.range, base: lowered, suffix: suffix, derived: lowered, verbCue: cue,
                                       pastRead: false))
            }
        }
        guard !pending.isEmpty else { return Output(text: text, entries: [:]) }

        // Part-of-speech tags, computed once and only when some word's reading depends on them.
        var tags: [Int: NLTag]?
        func tag(at location: Int) -> NLTag? {
            if tags == nil {
                var map: [Int: NLTag] = [:]
                let tagger = NLTagger(tagSchemes: [.lexicalClass])
                tagger.string = text
                tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                                     options: [.omitWhitespace, .omitPunctuation]) { t, r in
                    if let t { map[NSRange(r, in: text).location] = t }
                    return true
                }
                tags = map
            }
            return tags?[location]
        }

        func tag(for p: Pending) -> NLTag? {
            // "read": tense, not part of speech. The table's adjective slot holds the past reading.
            if p.base == "read" { return p.pastRead ? .adjective : nil }
            if p.verbCue { return .verb }
            return tag(at: p.range.location)
        }

        for p in pending {
            if p.derived == nil {
                let t = tag(for: p)
                guard heteronyms.differsFromDefault(p.base, tag: t),
                      let ph = heteronyms.phonemes(for: p.base, tag: t),
                      let code = Heteronyms.code(for: t)?.lowercased() else { continue }
                let token = p.base + tokenMarker + code
                entries[token] = ph
                edits.append(Edit(range: p.range, replacement: token + p.suffix))
                continue
            }
            // Inflected word missing from the lexicon: derive from a known stem. Retry with the
            // part of speech if the stem is itself a heteronym.
            var usedHeteronymStem = false
            let plain = SuffixMorphology.derive(p.base) { stem in
                if heteronyms.contains(stem) { usedHeteronymStem = true }
                return lookup(stem)
            }
            guard plain != nil else { continue }
            if !usedHeteronymStem {
                entries[p.base] = plain
                continue
            }
            let t = tag(for: p)
            var tagDependent = false
            let tagged = SuffixMorphology.derive(p.base, roleLookup: { stem, role in
                guard let variants = heteronyms.table[stem] else { return lookup(stem) }
                switch role {
                case .verb: return variants["V"] ?? variants["D"]
                case .adjective: return variants["A"] ?? variants["D"]
                case .any:
                    tagDependent = true
                    return heteronyms.phonemes(for: stem, tag: t)
                }
            })
            guard let ph = tagged else { continue }
            let code = tagDependent ? (Heteronyms.code(for: t)?.lowercased() ?? "d") : "d"
            let token = p.base + tokenMarker + code
            entries[token] = ph
            edits.append(Edit(range: p.range, replacement: token + p.suffix))
        }

        guard !edits.isEmpty else { return Output(text: text, entries: entries) }
        let out = NSMutableString(string: text)
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
            out.replaceCharacters(in: e.range, with: e.replacement)
        }
        return Output(text: out as String, entries: entries)
    }
}
