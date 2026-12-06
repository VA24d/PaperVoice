import Foundation
import PaperModel
import Testing
@testable import NeuralTTS

@Suite("NeuralTTS")
struct NeuralTTSTests {

    @Test("AppleSpeechEngine synthesizes Hello world to non-empty mono Float PCM")
    func appleSpeechSynthesizesHelloWorld() async throws {
        let engine = AppleSpeechEngine()
        let state = await engine.state()
        #expect(state == .ready)

        let voices = await engine.voices()
        guard let voice = voices.first else {
            // Skip cleanly on headless environments without speech voices installed.
            return
        }

        // Verify sorting: premium <= enhanced <= default
        let rank: [String: Int] = ["premium": 0, "enhanced": 1, "default": 2]
        let ranks = voices.map { rank[$0.quality] ?? 3 }
        #expect(ranks == ranks.sorted())

        let audio = try await engine.synthesize("Hello world.", voiceID: voice.id, speed: 1.0)
        #expect(!audio.samples.isEmpty)
        #expect(audio.sampleRate > 0)
        #expect(audio.duration > 0)
    }

    @Test("KokoroEngine reports .notInstalled for an empty directory")
    func kokoroStateNotInstalledOnEmptyDir() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PaperVoice-KokoroEmpty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = KokoroEngine(modelDirectory: tempDir)
        let state = await engine.state()
        #expect(state == .notInstalled)

        let voices = await engine.voices()
        let ids = Set(voices.map(\.id))
        #expect(ids.contains("af_heart"))
        #expect(ids.contains("af_bella"))
        #expect(ids.contains("am_michael"))
        #expect(ids.contains("bf_emma"))
        #expect(voices.allSatisfy { $0.quality == "neural" })

        await #expect(throws: NeuralTTSError.modelNotInstalled) {
            _ = try await engine.synthesize("Hello world.", voiceID: "af_heart", speed: 1.0)
        }
    }

    @Test("TextChunker keeps chunks under limit and never splits words")
    func textChunkerRespectsLimitAndWords() {
        let sample = """
        Modern scientific papers frequently combine dense mathematical notation, empirical evaluations, \
        and multi-clause prose; however, neural text-to-speech models enforce strict input token limits. \
        When a long sentence appears without periods, the splitter should break cleanly at semicolons, \
        colons, or commas before falling back to whitespace, and it must never cut any individual word \
        in half—even near numbers like 3.14159 or identifiers like arXiv:2504.04699.
        """
        let limit = 90
        let chunks = TextChunker.split(sample, maxCharacters: limit)

        #expect(chunks.count > 1)
        for chunk in chunks {
            #expect(!chunk.isEmpty)
            #expect(chunk.count <= limit)
        }

        let originalWords = sample.split(whereSeparator: \.isWhitespace).map(String.init)
        let chunkedWords = chunks.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        #expect(chunkedWords == originalWords)
    }

    @Test("TextChunker prefers clause boundaries over mid-clause whitespace")
    func textChunkerPrefersClauseBoundaries() {
        let text = "First clause ends here, and the second clause continues for quite a while before stopping."
        let chunks = TextChunker.split(text, maxCharacters: 45)
        #expect(chunks.first == "First clause ends here,")
        for chunk in chunks {
            #expect(chunk.count <= 45)
        }
    }

    @Test("Lexicon applies pronunciation overrides at word boundaries")
    func lexiconAppliesOverrides() {
        let lexicon = Lexicon.default
        let input = "See arXiv and GitHub for CVE-2024-1234 details, not cve lowercase."
        let output = lexicon.apply(to: input)
        #expect(output == "See archive and Git Hub for C V E-2024-1234 details, not cve lowercase.")
    }

    @Test(
        "KokoroEngine downloads real model and synthesizes audio (opt-in)",
        .enabled(if: ProcessInfo.processInfo.environment["PAPERVOICE_KOKORO_IT"] == "1")
    )
    func kokoroRealDownloadAndSynthesis() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PaperVoice-KokoroIT-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = KokoroEngine(modelDirectory: tempDir)
        #expect(await engine.state() == .notInstalled)

        try await engine.prepare { _ in }
        #expect(await engine.state() == .ready)

        let audio = try await engine.synthesize(
            "Hello world from arXiv and GitHub.",
            voiceID: "af_heart",
            speed: 1.0
        )
        #expect(audio.sampleRate == 24_000)
        #expect(!audio.samples.isEmpty)
    }
}

@Test("AudioTrim removes edge silence and keeps a short pad")
func audioTrimEdges() {
    let sr = 1000.0
    let samples = [Float](repeating: 0, count: 500) + [Float](repeating: 0.5, count: 100) + [Float](repeating: 0, count: 700)
    let out = AudioTrim.trimSilence(samples, sampleRate: sr, keep: 0.04)
    #expect(out.count == 100 + 2 * 40)
    #expect(AudioTrim.trimSilence([Float](repeating: 0, count: 50), sampleRate: sr).isEmpty)
}

@Suite struct AcronymPhonemeTests {
    private let letters: [Character: String] = ["L": "ˈɛl", "M": "ˈɛm", "G": "ʤˈi", "P": "pˈi", "T": "tˈi",
                                                "R": "ˈɑɹ", "A": "ˈA", "I": "ˈI", "F": "ˈɛf", "S": "ˈɛs"]

    @Test func joinsSpelledRunsIntoOneToken() {
        let (text, tokens) = AcronymPhonemes.join("We train L L Ms and G P T, part II.")
        #expect(text == "We train LLMs and GPT, part II.")
        #expect(tokens["LLMs"] == AcronymPhonemes.Token(letters: ["L", "L", "M"], plural: true))
        #expect(tokens["GPT"] != nil)
        #expect(tokens["II"] == nil)
    }

    @Test func mainStressOnlyOnLastLetter() {
        let llms = AcronymPhonemes.phonemes(for: .init(letters: ["L", "L", "M"], plural: true), letterPhonemes: letters)
        #expect(llms == "ˌɛlɛlˈɛmz")
        let gpt = AcronymPhonemes.phonemes(for: .init(letters: ["G", "P", "T"], plural: false), letterPhonemes: letters)
        #expect(gpt == "ʤˌipitˈi")
        // "A I" keeps a light stress on the I so the two vowels stay apart.
        let rlaif = AcronymPhonemes.phonemes(for: .init(letters: ["R", "L", "A", "I", "F"], plural: false), letterPhonemes: letters)
        #expect(rlaif == "ˌɑɹɛlAˌIˈɛf")
    }

    @Test("PocketEngine reports .notInstalled for an empty directory and only offers alba")
    func pocketStateNotInstalledOnEmptyDir() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PaperVoice-PocketEmpty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let engine = PocketEngine(modelDirectory: tempDir)
        #expect(await engine.state() == .notInstalled)
        #expect(await engine.voices().map(\.id) == ["alba"])
        await #expect(throws: NeuralTTSError.modelNotInstalled) {
            _ = try await engine.synthesize("Hello world.", voiceID: "alba", speed: 1.0)
        }
    }

    @Test("PocketEngine.prepareText spaces unspaced acronyms but keeps words and Roman numerals")
    func pocketPrepareText() {
        let out = PocketEngine.prepareText("LLMs and GPT beat SAST on Section IV.")
        #expect(out.contains("L L M's"))
        #expect(out.contains("G P T"))
        #expect(out.contains("SAST"))
        #expect(out.contains("IV"))
    }

    @Test("VoiceEngineChoice decodes legacy values and falls back to kokoro for unknown ones")
    func voiceEngineChoiceCodable() throws {
        let dec = JSONDecoder()
        let apple = try dec.decode([VoiceEngineChoice].self, from: Data(#"["apple","pocket","kokoro","future"]"#.utf8))
        #expect(apple == [.apple, .pocket, .kokoro, .kokoro])
        let enc = try JSONEncoder().encode(VoiceEngineChoice.pocket)
        #expect(String(decoding: enc, as: UTF8.self) == "\"pocket\"")
    }
}
