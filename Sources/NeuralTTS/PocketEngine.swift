import FluidAudio
import Foundation
import PaperModel

/// On-device PocketTTS CoreML text-to-speech engine backed by FluidAudio.
///
/// Uses Kyutai's English v2.1 PocketTTS pack (`FluidInference/pocket-tts-coreml`,
/// SentencePiece tokenizer, default voice `"alba"`).
public final class PocketEngine: SpeechEngine {
    public let id = "pocket"
    public let displayName = "Pocket TTS"
    public static let defaultVoiceID = PocketTtsConstants.defaultVoice
    public static let estimatedDownloadSize = "~500 MB"
    public let modelDirectory: URL

    private let lexicon: Lexicon
    private let worker: PocketWorker

    public init(modelDirectory: URL, lexicon: Lexicon = .default) {
        self.modelDirectory = modelDirectory
        self.lexicon = lexicon
        self.worker = PocketWorker(modelDirectory: modelDirectory)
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

    public func synthesize(_ text: String, voiceID: String, speed: Double) async throws -> SynthesizedAudio {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SynthesizedAudio(samples: [], sampleRate: Double(PocketTtsConstants.audioSampleRate))
        }
        return try await worker.synthesize(
            trimmed,
            voiceID: voiceID,
            speed: speed,
            lexicon: lexicon
        )
    }

    static let englishVoices: [VoiceInfo] = [
        VoiceInfo(id: "alba", name: "Alba (English)", language: "en-US", quality: "neural"),
    ]

    // MARK: - Text Preparation

    private static let acronymRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9'])([A-Z]{2,5})(s)?(?![A-Za-z0-9])"#
    )
    private static let romanNumerals: Set<String> = [
        "II", "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII",
    ]
    private static let pronounceableAcronyms: Set<String> = [
        "SAST", "NASA", "ORPO", "BERT", "BLEU", "ROUGE", "GLUE", "DARPA",
        "MNIST", "CIFAR", "CUDA", "JSON", "YAML", "SIMD", "RISC", "CISC",
        "BIOS", "CMOS", "DRAM", "SRAM", "VRAM", "ASCII", "UNIX", "LINUX",
        "POSIX", "GZIP", "ZLIB", "STEM", "MOOC", "AIDS", "SARS", "COVID",
        "GAN", "BASH", "PERL", "LISP", "RUST", "JAVA", "RUBY", "DART",
        "SWIFT", "BLAS", "NORM", "ADAM", "LORA", "QLORA", "ELMO", "WGAN",
        "DCGAN", "YOLO", "CLIP", "BLIP", "FLAN", "PALM", "BARD", "BART",
        "QWEN", "SWAG", "SVEN", "APPS", "RAG", "LIME", "SHAP", "SPEC", "NIST",
        "THE", "AND", "FOR", "WITH", "FROM", "THAT", "THIS", "WORK",
        "PART", "DATA", "CASE", "NOTE", "TRUE", "FALSE", "NULL", "NONE",
        "STEP", "TASK", "CODE", "EVAL", "PASS",
    ]

    /// Prepares text for PocketTTS's SentencePiece tokenizer.
    ///
    /// Applies `lexicon` pronunciation respellings (e.g., `arXiv` -> `archive`,
    /// `LaTeX` -> `lay tech`) and ensures unspaced all-caps letter runs like `LLMs`
    /// are spaced (`L L M's`; the apostrophe makes the plural read as "LLMs") without collapsing already-spaced letter runs, since
    /// PocketTTS drops letters on joined runs (`LLMs` -> `"LMs"`).
    public static func prepareText(_ text: String, lexicon: Lexicon = .default) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let lexiconApplied = lexicon.apply(to: trimmed)
        let ns = NSMutableString(string: lexiconApplied)
        let matches = acronymRegex.matches(
            in: lexiconApplied,
            range: NSRange(location: 0, length: ns.length)
        )
        for match in matches.reversed() {
            let word = ns.substring(with: match.range(at: 1))
            let hasPlural = match.range(at: 2).location != NSNotFound
            if romanNumerals.contains(word) && !hasPlural {
                continue
            }
            if pronounceableAcronyms.contains(word) {
                continue
            }
            let spaced = word.map(String.init).joined(separator: " ") + (hasPlural ? "'s" : "")
            ns.replaceCharacters(in: match.range, with: spaced)
        }
        return ns as String
    }
}

private actor PocketWorker {
    private static let maxChunkCharacters = 320
    private static let interChunkSilenceSeconds = 0.08

    private let modelDirectory: URL
    private var manager: PocketTtsManager?
    private var downloadProgress: Double?
    private var loadFailureReason: String?

    init(modelDirectory: URL) {
        self.modelDirectory = modelDirectory
    }

    func state() -> EngineState {
        if let progress = downloadProgress {
            return .downloading(progress: progress)
        }
        if let loadFailureReason {
            return .unavailable(loadFailureReason)
        }
        if manager != nil || Self.areRequiredModelsPresent(in: modelDirectory) {
            return .ready
        }
        return .notInstalled
    }

    func prepare(progress: @Sendable @escaping (Double) -> Void) async throws {
        if manager != nil, Self.areRequiredModelsPresent(in: modelDirectory) {
            loadFailureReason = nil
            progress(1.0)
            return
        }

        loadFailureReason = nil
        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)

        downloadProgress = 0.0
        progress(0.0)
        defer { downloadProgress = nil }

        // Phase 1 (0.00 -> 0.88): CoreML bundles + constants_bin (SentencePiece + alba voice)
        let languageRoot = try await PocketTtsResourceDownloader.ensureModels(
            language: .english,
            directory: modelDirectory,
            precision: .fp16,
            placement: .gpu
        ) { [weak self] dl in
            let scaled = min(max(dl.fractionCompleted, 0), 1) * 0.88
            progress(scaled)
            Task { await self?.updateProgress(scaled) }
        }

        // Phase 2 (0.88 -> 0.90): Ensure default voice conditioning is present
        _ = try await PocketTtsResourceDownloader.ensureVoice(
            PocketEngine.defaultVoiceID,
            language: .english,
            languageRoot: languageRoot
        )
        downloadProgress = 0.90
        progress(0.90)

        guard Self.areRequiredModelsPresent(in: modelDirectory) else {
            throw NeuralTTSError.modelNotInstalled
        }

        // Phase 3 (0.90 -> 1.00): Load CoreML models into PocketTtsManager once
        _ = try await ensureLoadedManager()
        downloadProgress = 1.0
        progress(1.0)
    }

    func synthesize(
        _ text: String,
        voiceID: String,
        speed _: Double,
        lexicon: Lexicon
    ) async throws -> SynthesizedAudio {
        let mgr = try await ensureLoadedManager()
        let prepared = PocketEngine.prepareText(text, lexicon: lexicon)
        let chunks = TextChunker.split(prepared, maxCharacters: Self.maxChunkCharacters)
        let sampleRate = Double(PocketTtsConstants.audioSampleRate)

        guard !chunks.isEmpty else {
            return SynthesizedAudio(samples: [], sampleRate: sampleRate)
        }

        // Only "alba" is published reliably for English; guard against 404s on unknown IDs.
        let resolvedVoice = PocketEngine.englishVoices.first(where: { $0.id == voiceID })?.id
            ?? PocketEngine.defaultVoiceID
        let silenceCount = Int(Self.interChunkSilenceSeconds * sampleRate)
        let silence = [Float](repeating: 0, count: silenceCount)

        var combined: [Float] = []
        for chunk in chunks {
            try Task.checkCancellation()
            let result = try await mgr.synthesizeDetailed(
                text: chunk,
                voice: resolvedVoice
            )
            let trimmed = AudioTrim.trimSilence(result.samples, sampleRate: sampleRate)
            guard !trimmed.isEmpty else { continue }
            if !combined.isEmpty {
                combined.append(contentsOf: silence)
            }
            combined.append(contentsOf: trimmed)
        }

        return SynthesizedAudio(samples: combined, sampleRate: sampleRate)
    }

    private func updateProgress(_ value: Double) {
        if downloadProgress != nil {
            downloadProgress = value
        }
    }

    private func ensureLoadedManager() async throws -> PocketTtsManager {
        if let manager {
            return manager
        }
        guard Self.areRequiredModelsPresent(in: modelDirectory) else {
            throw NeuralTTSError.modelNotInstalled
        }
        let mgr = PocketTtsManager(
            defaultVoice: PocketEngine.defaultVoiceID,
            language: .english,
            directory: modelDirectory,
            precision: .fp16,
            placement: .gpu,
            computeUnits: .default
        )
        do {
            try await mgr.initialize()
            loadFailureReason = nil
            self.manager = mgr
            return mgr
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            loadFailureReason = error.localizedDescription
            throw error
        }
    }

    static func languageRoot(in directory: URL) -> URL {
        directory
            .appendingPathComponent(PocketTtsConstants.defaultModelsSubdirectory, isDirectory: true)
            .appendingPathComponent(Repo.pocketTts.folderName, isDirectory: true)
            .appendingPathComponent(PocketTtsLanguage.english.repoSubdirectory, isDirectory: true)
    }

    static func areRequiredModelsPresent(in directory: URL) -> Bool {
        let fm = FileManager.default
        let root = languageRoot(in: directory)
        let required = ModelNames.PocketTTS.requiredModels(precision: .fp16, placement: .gpu)

        for item in required {
            let itemURL = root.appendingPathComponent(item)
            if item.hasSuffix(".mlmodelc") {
                if !fm.fileExists(atPath: itemURL.appendingPathComponent("coremldata.bin").path) {
                    return false
                }
            } else if item == ModelNames.PocketTTS.constantsBinDir {
                let requiredConstants = [
                    "bos_emb.bin",
                    "text_embed_table.bin",
                    "tokenizer.model",
                    "\(PocketEngine.defaultVoiceID).safetensors",
                ]
                for file in requiredConstants {
                    if !fm.fileExists(atPath: itemURL.appendingPathComponent(file).path) {
                        return false
                    }
                }
            } else if !fm.fileExists(atPath: itemURL.path) {
                return false
            }
        }

        return true
    }
}
