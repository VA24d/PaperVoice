import FluidAudio
import Foundation
import PaperModel

public enum NeuralTTSError: Error, LocalizedError, Sendable, Equatable {
    case modelNotInstalled
    case emptyAudio
    case synthesisFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled:
            return "Kokoro neural voice models are not installed yet."
        case .emptyAudio:
            return "Speech synthesis produced no audio samples."
        case .synthesisFailed(let detail):
            return "Kokoro synthesis failed: \(detail)"
        }
    }
}

/// On-device Kokoro-82M CoreML text-to-speech engine backed by FluidAudio.
public final class KokoroEngine: SpeechEngine {
    public let id = "kokoro"
    public let displayName = "Kokoro Neural"
    public let modelDirectory: URL

    private let lexicon: Lexicon
    private let worker: KokoroWorker

    public init(modelDirectory: URL, lexicon: Lexicon = .default) {
        self.modelDirectory = modelDirectory
        self.lexicon = lexicon
        self.worker = KokoroWorker(modelDirectory: modelDirectory)
    }

    public func state() async -> EngineState {
        await worker.state()
    }

    public func prepare(progress: @Sendable @escaping (Double) -> Void) async throws {
        try await worker.prepare(progress: progress)
    }

    public func voices() async -> [VoiceInfo] {
        Self.englishVoices
    }

    /// Phonemes Kokoro would speak for `text` (after the lexicon). For diagnosing pronunciation.
    public func phonemes(for text: String) async throws -> String {
        try await worker.phonemes(for: lexicon.apply(to: text))
    }

    public func synthesize(_ text: String, voiceID: String, speed: Double) async throws -> SynthesizedAudio {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SynthesizedAudio(samples: [], sampleRate: Double(KokoroAneConstants.sampleRate))
        }
        return try await worker.synthesize(
            trimmed,
            voiceID: voiceID,
            speed: speed,
            lexicon: lexicon
        )
    }

    static let englishVoices: [VoiceInfo] = [
        // US English — primary voices first
        VoiceInfo(id: "af_heart", name: "Heart (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_bella", name: "Bella (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_michael", name: "Michael (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "bf_emma", name: "Emma (UK Female)", language: "en-GB", quality: "neural"),
        VoiceInfo(id: "bm_george", name: "George (UK Male)", language: "en-GB", quality: "neural"),

        // Additional US Female
        VoiceInfo(id: "af_alloy", name: "Alloy (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_aoede", name: "Aoede (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_jessica", name: "Jessica (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_kore", name: "Kore (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_nicole", name: "Nicole (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_nova", name: "Nova (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_river", name: "River (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_sarah", name: "Sarah (US Female)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "af_sky", name: "Sky (US Female)", language: "en-US", quality: "neural"),

        // Additional US Male
        VoiceInfo(id: "am_adam", name: "Adam (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_echo", name: "Echo (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_eric", name: "Eric (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_fenrir", name: "Fenrir (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_liam", name: "Liam (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_onyx", name: "Onyx (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_puck", name: "Puck (US Male)", language: "en-US", quality: "neural"),
        VoiceInfo(id: "am_santa", name: "Santa (US Male)", language: "en-US", quality: "neural"),

        // Additional UK Female & Male
        VoiceInfo(id: "bf_alice", name: "Alice (UK Female)", language: "en-GB", quality: "neural"),
        VoiceInfo(id: "bf_isabella", name: "Isabella (UK Female)", language: "en-GB", quality: "neural"),
        VoiceInfo(id: "bf_lily", name: "Lily (UK Female)", language: "en-GB", quality: "neural"),
        VoiceInfo(id: "bm_daniel", name: "Daniel (UK Male)", language: "en-GB", quality: "neural"),
        VoiceInfo(id: "bm_fable", name: "Fable (UK Male)", language: "en-GB", quality: "neural"),
        VoiceInfo(id: "bm_lewis", name: "Lewis (UK Male)", language: "en-GB", quality: "neural"),
    ]
}

private actor KokoroWorker {
    private static let maxChunkCharacters = 320
    private static let interChunkSilenceSeconds = 0.08

    private let modelDirectory: URL
    private var manager: KokoroAneManager?
    private var downloadProgress: Double?

    init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
    }

    func state() -> EngineState {
        if let progress = downloadProgress {
            return .downloading(progress: progress)
        }
        if manager != nil || Self.areRequiredModelsPresent(in: modelDirectory) {
            return .ready
        }
        return .notInstalled
    }

    func prepare(progress: @Sendable @escaping (Double) -> Void) async throws {
        if manager != nil, Self.areRequiredModelsPresent(in: modelDirectory) {
            progress(1.0)
            return
        }

        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)

        downloadProgress = 0.0
        progress(0.0)
        defer { downloadProgress = nil }

        // Phase 1 (0.00 -> 0.80): CoreML 7-stage model chain + vocab + default voice
        try await KokoroAneResourceDownloader.ensureModels(
            variant: .english,
            directory: modelDirectory
        ) { [weak self] dl in
            let scaled = min(max(dl.fractionCompleted, 0), 1) * 0.80
            progress(scaled)
            Task { await self?.updateProgress(scaled) }
        }

        // Phase 2 (0.80 -> 0.90): English G2P CoreML encoder/decoder + vocab
        try await KokoroAneResourceDownloader.ensureG2PAssets(
            directory: modelDirectory
        ) { [weak self] dl in
            let scaled = 0.80 + min(max(dl.fractionCompleted, 0), 1) * 0.10
            progress(scaled)
            Task { await self?.updateProgress(scaled) }
        }

        // Phase 3 (0.90 -> 0.92): Misaki English pronunciation lexicon (best-effort)
        _ = await KokoroAneResourceDownloader.ensureEnglishLexicon(directory: modelDirectory)
        downloadProgress = 0.92
        progress(0.92)

        guard Self.areRequiredModelsPresent(in: modelDirectory) else {
            throw NeuralTTSError.modelNotInstalled
        }

        // Phase 4 (0.92 -> 1.00): Load CoreML models into KokoroAneManager once
        _ = try await ensureLoadedManager()
        downloadProgress = 1.0
        progress(1.0)
    }

    func synthesize(
        _ text: String,
        voiceID: String,
        speed: Double,
        lexicon: Lexicon
    ) async throws -> SynthesizedAudio {
        let mgr = try await ensureLoadedManager()
        let rewritten = await preparePronunciations(in: try await prepareAcronyms(in: lexicon.apply(to: text), manager: mgr), manager: mgr)
        let chunks = TextChunker.split(rewritten, maxCharacters: Self.maxChunkCharacters)
        let sampleRate = Double(KokoroAneConstants.sampleRate)

        guard !chunks.isEmpty else {
            return SynthesizedAudio(samples: [], sampleRate: sampleRate)
        }

        let resolvedVoice = voiceID.isEmpty ? KokoroAneConstants.defaultVoice : voiceID
        let clampedSpeed = Float(min(max(speed, 0.5), 2.5))
        let silenceCount = Int(Self.interChunkSilenceSeconds * sampleRate)
        let silence = [Float](repeating: 0, count: silenceCount)

        var combined: [Float] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let result = try await mgr.synthesizeDetailed(
                text: chunk,
                voice: resolvedVoice,
                speed: clampedSpeed
            )
            if index > 0, !combined.isEmpty, !result.samples.isEmpty {
                combined.append(contentsOf: silence)
            }
            combined.append(contentsOf: result.samples)
        }

        return SynthesizedAudio(samples: combined, sampleRate: sampleRate)
    }

    func phonemes(for text: String) async throws -> String {
        let mgr = try await ensureLoadedManager()
        let prepared = await preparePronunciations(in: try await prepareAcronyms(in: text, manager: mgr), manager: mgr)
        return try await mgr.englishPhonemes(for: prepared)
    }

    // MARK: Acronyms

    private var letterPhonemes: [Character: String] = [:]
    /// One merged custom lexicon for FluidAudio: acronyms, derived inflections, heteronym tokens.
    private var acronymLexicon: [String: String] = [:]
    private var misaki: MisakiLexicon?
    /// `PAPERVOICE_PRONUNCIATION_FIXES=off` (read when the engine is created) disables the fixes, to compare.
    private let pronunciationFixesEnabled =
        ProcessInfo.processInfo.environment["PAPERVOICE_PRONUNCIATION_FIXES"] != "off"

    /// Loads Misaki's lexicon once (lazily), so unknown inflections can be derived from stems.
    private func misakiLexicon() -> MisakiLexicon {
        if let misaki { return misaki }
        let url = modelDirectory.appendingPathComponent(Repo.kokoro.folderName, isDirectory: true)
            .appendingPathComponent("us_lexicon_cache.json")
        let loaded = MisakiLexicon.load(from: url)
        misaki = loaded
        return loaded
    }

    /// Gives heteronyms their part-of-speech reading and derives missing inflections (see
    /// `PronunciationFixes`), registering the results in the custom lexicon.
    private func preparePronunciations(in text: String, manager mgr: KokoroAneManager) async -> String {
        guard pronunciationFixesEnabled else { return text }
        let lex = misakiLexicon()
        let out = PronunciationFixes.rewrite(
            text, heteronyms: .bundled, lookup: { lex.phonemes(for: $0) },
            canDerive: !lex.isEmpty, existing: acronymLexicon)
        var added = false
        for (k, v) in out.entries where acronymLexicon[k] != v {
            acronymLexicon[k] = v
            added = true
        }
        if added { await mgr.setEnglishCustomLexicon(acronymLexicon) }
        return out.text
    }
    static let acronymStyle: AcronymPhonemes.Style =
        ProcessInfo.processInfo.environment["PAPERVOICE_ACRONYM_STYLE"] == "all" ? .secondaryOnAll : .secondaryOnFirst

    /// Joins spelled letter runs ("L L Ms") into one token and registers a quick pronunciation for
    /// it, so Kokoro says "LLMs" as one word instead of three stressed letters.
    private func prepareAcronyms(in text: String, manager mgr: KokoroAneManager) async throws -> String {
        if ProcessInfo.processInfo.environment["PAPERVOICE_ACRONYM_STYLE"] == "off" { return text }
        let (joined, tokens) = AcronymPhonemes.join(text)
        guard !tokens.isEmpty else { return text }
        if letterPhonemes.isEmpty {
            for scalar in UnicodeScalar("A").value...UnicodeScalar("Z").value {
                let letter = Character(UnicodeScalar(scalar)!)
                letterPhonemes[letter] = try await mgr.englishPhonemes(for: String(letter))
            }
        }
        var added = false
        for (token, info) in tokens where acronymLexicon[token] == nil {
            guard let ph = AcronymPhonemes.phonemes(for: info, letterPhonemes: letterPhonemes,
                                                    style: Self.acronymStyle) else { continue }
            acronymLexicon[token] = ph
            added = true
        }
        if added { await mgr.setEnglishCustomLexicon(acronymLexicon) }
        return joined
    }

    private func updateProgress(_ value: Double) {
        if downloadProgress != nil {
            downloadProgress = value
        }
    }

    private func ensureLoadedManager() async throws -> KokoroAneManager {
        if let manager {
            return manager
        }
        guard Self.areRequiredModelsPresent(in: modelDirectory) else {
            throw NeuralTTSError.modelNotInstalled
        }
        let mgr = KokoroAneManager(variant: .english, directory: modelDirectory)
        try await mgr.initialize()
        self.manager = mgr
        return mgr
    }

    static func areRequiredModelsPresent(in directory: URL) -> Bool {
        let fm = FileManager.default
        let aneDir = directory.appendingPathComponent(Repo.kokoroAne.folderName, isDirectory: true)
        for item in ModelNames.KokoroAne.requiredModels {
            let itemURL = aneDir.appendingPathComponent(item)
            if item.hasSuffix(".mlmodelc") {
                if !fm.fileExists(atPath: itemURL.appendingPathComponent("coremldata.bin").path) {
                    return false
                }
            } else if !fm.fileExists(atPath: itemURL.path) {
                return false
            }
        }

        let kokoroDir = directory.appendingPathComponent(Repo.kokoro.folderName, isDirectory: true)
        for item in ModelNames.G2P.requiredModels {
            let itemURL = kokoroDir.appendingPathComponent(item)
            if item.hasSuffix(".mlmodelc") {
                if !fm.fileExists(atPath: itemURL.appendingPathComponent("coremldata.bin").path) {
                    return false
                }
            } else if !fm.fileExists(atPath: itemURL.path) {
                return false
            }
        }

        return true
    }
}
