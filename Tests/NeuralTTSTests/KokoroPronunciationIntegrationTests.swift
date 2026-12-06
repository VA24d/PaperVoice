import Foundation
import Testing
@testable import NeuralTTS

/// Opt-in: needs the Kokoro models. Run with
/// `PAPERVOICE_KOKORO_IT=1 PAPERVOICE_KOKORO_MODELS=<dir> [PAPERVOICE_KOKORO_OUT=<dir for WAVs>]`.
@Suite("Kokoro pronunciation (model)")
struct KokoroPronunciationIntegrationTests {
    static let env = ProcessInfo.processInfo.environment
    static let enabled = env["PAPERVOICE_KOKORO_IT"] == "1" && env["PAPERVOICE_KOKORO_MODELS"] != nil

    /// Misaki's own phonemes for each sentence (us_gold.json readings, suffix rules for the rest).
    static let cases: [(text: String, gold: String)] = [
        ("These capabilities matter.", "ðˈiz kˌApəbˈɪləɾiz mˈæɾəɹ."),
        ("We conduct experiments.", "wi kəndˈʌkt ɪkspˈɛɹᵻmənts."),
        ("Their conduct was poor.", "ðɛɹ kˈɑndˌʌkt wʌz pˈʊɹ."),
        ("We present the results in the present paper.", "wi pɹizˈɛnt ðə ɹizˈʌlts ɪn ðə pɹˈɛzᵊnt pˈApəɹ."),
        ("Record the record.", "ɹəkˈɔɹd ðə ɹˈɛkəɹd."),
        ("It increases.", "ɪt ɪnkɹˈisᵻz."),
        ("an increase", "ɐn ˈɪnkɹˌis"),
    ]

    private func writeWAV(_ audio: (samples: [Float], sampleRate: Double), to url: URL) throws {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let rate = UInt32(audio.sampleRate)
        d.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + audio.samples.count * 2))
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(UInt32(audio.samples.count * 2))
        for s in audio.samples { u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32767))) }
        try d.write(to: url)
    }

    @Test("phonemes and audio before/after the pronunciation fixes", .enabled(if: enabled))
    func beforeAfter() async throws {
        let dir = URL(fileURLWithPath: Self.env["PAPERVOICE_KOKORO_MODELS"]!)
        setenv("PAPERVOICE_PRONUNCIATION_FIXES", "off", 1)
        let before = KokoroEngine(modelDirectory: dir)
        _ = try await before.phonemes(for: "warm up")
        setenv("PAPERVOICE_PRONUNCIATION_FIXES", "on", 1)
        let after = KokoroEngine(modelDirectory: dir)
        let t0 = Date()
        _ = try await after.phonemes(for: "warm up")
        print("PHON load+first (after engine):", Int(Date().timeIntervalSince(t0) * 1000), "ms")
        let out = Self.env["PAPERVOICE_KOKORO_OUT"].map { URL(fileURLWithPath: $0) }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }

        for (i, c) in Self.cases.enumerated() {
            let b = try await before.phonemes(for: c.text)
            let a = try await after.phonemes(for: c.text)
            print("PHON [\(c.text)]\n   before: \(b)\n   after:  \(a)\n   gold:   \(c.gold)")
            if let out {
                let wb = try await before.synthesize(c.text, voiceID: "af_heart", speed: 1)
                try writeWAV((wb.samples, wb.sampleRate), to: out.appendingPathComponent("\(i)-before.wav"))
                let wa = try await after.synthesize(c.text, voiceID: "af_heart", speed: 1)
                try writeWAV((wa.samples, wa.sampleRate), to: out.appendingPathComponent("\(i)-after.wav"))
            }
        }
        // The fixed engine must reproduce Misaki for the heteronym and inflection cases.
        let a1 = try await after.phonemes(for: "We conduct experiments.")
        #expect(a1.contains("kəndˈʌkt"))
        let a2 = try await after.phonemes(for: "These capabilities matter.")
        #expect(a2.contains("kˌApəbˈɪləTiz"))  // FluidAudio writes the flap as T)
        let a3 = try await after.phonemes(for: "Their conduct was poor.")
        #expect(a3.contains("kˈɑndˌʌkt"))
    }

    private func residentMB() -> Double {
        var info = mach_task_basic_info(); var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
    }

    @Test("lexicon load time, memory and per-sentence cost", .enabled(if: enabled))
    func cost() {
        let url = URL(fileURLWithPath: Self.env["PAPERVOICE_KOKORO_MODELS"]!).appendingPathComponent("kokoro/us_lexicon_cache.json")
        let m0 = residentMB(); let t0 = Date()
        let lex = MisakiLexicon.load(from: url)
        let loadMS = Date().timeIntervalSince(t0) * 1000; let m1 = residentMB()
        print("PERF lexicon load \(Int(loadMS)) ms, resident +\(Int(m1 - m0)) MB, entries \(lex.isEmpty ? 0 : 1)")
        #expect(lex.phonemes(for: "capability") == "kˌApəbˈɪləɾi")
        #expect(lex.phonemes(for: "aahing") == "ˈɑɪŋ")
        #expect(lex.phonemes(for: "zymurgy") != nil)
        let sentences = [
            "These capabilities matter, and the studies we conduct show that models improve with scale.",
            "We present a method for running experiments on large language models in the present setting.",
            "The cat sat on the mat and looked out of the window at the garden below.",
        ]
        let het = Heteronyms.bundled
        for s in sentences { _ = PronunciationFixes.rewrite(s, heteronyms: het, lookup: { lex.phonemes(for: $0) }, canDerive: true) }
        let n = 500
        for s in sentences {
            let t = Date()
            for _ in 0..<n { _ = PronunciationFixes.rewrite(s, heteronyms: het, lookup: { lex.phonemes(for: $0) }, canDerive: true) }
            print("PERF \(String(format: "%.3f", Date().timeIntervalSince(t) * 1000 / Double(n))) ms/sentence: \(s.prefix(40))")
        }
    }
}
