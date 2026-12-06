import Foundation
import NaturalLanguage
import Testing
@testable import NeuralTTS

@Suite("Pronunciation fixes")
struct PronunciationFixesTests {
    /// Real Misaki phonemes for the stems used below.
    static let stems: [String: String] = [
        "capability": "kˌApəbˈɪləɾi", "study": "stˈʌdi", "conduct": "kˈɑndˌʌkt", "make": "mˌAk",
        "run": "ɹˈʌn", "use": "jˈuz", "analyse": "ˈænᵊlˌIz", "stop": "stˈɑp", "need": "nˈid",
        "wait": "wˈAt", "cat": "kˈæt", "hit": "hˈɪt", "test": "tˈɛst", "box": "bˈɑks", "push": "pˈʊʃ",
    ]
    static let lookup: @Sendable (String) -> String? = { stems[$0] }

    @Test("derives plurals, past tense and -ing from a known stem")
    func derivation() {
        let d = { (w: String) in SuffixMorphology.derive(w, lookup: Self.lookup) }
        #expect(d("capabilities") == "kˌApəbˈɪləɾiz")
        #expect(d("studies") == "stˈʌdiz")
        #expect(d("conducted") == "kˈɑndˌʌktᵻd")
        #expect(d("making") == "mˌAkɪŋ")
        #expect(d("running") == "ɹˈʌnɪŋ")
        #expect(d("uses") == "jˈuzᵻz")
        #expect(d("analyses") == "ˈænᵊlˌIzᵻz")
        #expect(d("studied") == "stˈʌdid")
        #expect(d("stopped") == "stˈɑpt")
        #expect(d("needed") == "nˈidᵻd")
        #expect(d("waited") == "wˈAɾᵻd")
        #expect(d("cats") == "kˈæts")
        #expect(d("boxes") == "bˈɑksᵻz")
        #expect(d("pushes") == "pˈʊʃᵻz")
        #expect(d("hitting") == "hˈɪɾɪŋ")
        #expect(d("testing") == "tˈɛstɪŋ")
        #expect(d("zzzs") == nil)
        #expect(d("glass") == nil)
    }

    static let het = Heteronyms.bundled

    @Test("bundled heteronym table loads and matches Misaki")
    func tableLoads() {
        #expect(Self.het.table.count > 500)
        #expect(Self.het.phonemes(for: "conduct", tag: .verb) == "kəndˈʌkt")
        #expect(Self.het.phonemes(for: "conduct", tag: .noun) == "kˈɑndˌʌkt")
        #expect(Self.het.phonemes(for: "record", tag: .verb) == "ɹəkˈɔɹd")
        #expect(Self.het.phonemes(for: "increase", tag: .noun) == "ˈɪnkɹˌis")
        #expect(Self.het.phonemes(for: "present", tag: .adjective) == "pɹˈɛzᵊnt")
    }

    private func rewrite(_ s: String) -> PronunciationFixes.Output {
        PronunciationFixes.rewrite(s, heteronyms: Self.het, lookup: Self.lookup, canDerive: true)
    }

    @Test("verb and noun uses of conduct get different readings")
    func conductTagging() {
        let verb = rewrite("We conduct experiments.")
        #expect(verb.text == "We conductqvxv experiments.")
        #expect(verb.entries["conductqvxv"] == "kəndˈʌkt")
        let noun = rewrite("Their conduct was poor.")
        #expect(noun.text == "Their conduct was poor.")  // default is already the noun reading
        #expect(noun.entries.isEmpty)
    }

    @Test("present: verb gets stress on the second syllable, adjective keeps the default")
    func presentTagging() {
        let verb = rewrite("We present results.")
        #expect(verb.entries["presentqvxv"] == "pɹizˈɛnt")
        let adj = rewrite("The present work is new.")
        #expect(adj.entries.isEmpty)
    }

    @Test("rewrite is stable, keeps capitalisation and possessives")
    func stability() {
        let a = rewrite("We conduct tests. Conduct's meaning varies; we conduct more.")
        let b = rewrite("We conduct tests. Conduct's meaning varies; we conduct more.")
        #expect(a == b)
        #expect(a.text.hasPrefix("We conductqvxv tests."))
        #expect(a.text.contains("conductqvxv more"))
        // Tokens are letters only, so FluidAudio's tokeniser keeps them whole.
        for token in a.entries.keys { #expect(token.allSatisfy { $0.isASCII && $0.isLetter && $0.isLowercase }) }
    }

    @Test("unknown inflections are registered under their own spelling")
    func derivedEntries() {
        let out = rewrite("These capabilities matter, and the studies run.")
        #expect(out.text == "These capabilities matter, and the studies run.")
        #expect(out.entries["capabilities"] == "kˌApəbˈɪləɾiz")
        #expect(out.entries["studies"] == "stˈʌdiz")
    }

    @Test("derived verb forms of a heteronym stem follow the part of speech")
    func heteronymStem() {
        let out = rewrite("We are conducting experiments.")
        // "conducting" is unknown here; its stem is a heteronym, so the verb reading is used.
        #expect(out.entries["conductingqvxv"] == "kəndˈʌktɪŋ")
        #expect(out.text.contains("conductingqvxv"))
    }

    @Test("acronyms and mixed case are left alone")
    func skips() {
        let out = rewrite("NASA uses iPhone and LLMs.")
        #expect(!out.text.contains(PronunciationFixes.tokenMarker + "n"))
        #expect(out.entries["iphone"] == nil)
    }
}
