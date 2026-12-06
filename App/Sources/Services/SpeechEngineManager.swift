@preconcurrency import AVFoundation
import Foundation
import NeuralTTS
import Observation
import PaperModel

@Observable
@MainActor
final class SpeechEngineManager {
    private enum Keys {
        static let engineChoice = "papervoice.engineChoice"
        static let voiceIDs = "papervoice.voiceIDs"
        static let playbackSpeed = "papervoice.playbackSpeed"
        static let speechSettings = "papervoice.speechSettings"
        static let readerPreferences = "papervoice.readerPreferences"
    }

    let kokoroEngine: KokoroEngine
    let pocketEngine: PocketEngine
    let appleEngine: AppleSpeechEngine

    var selectedEngineChoice: VoiceEngineChoice {
        didSet {
            UserDefaults.standard.set(selectedEngineChoice.rawValue, forKey: Keys.engineChoice)
            Task { await refreshVoices() }
        }
    }

    var selectedVoiceIDByEngine: [String: String] {
        didSet {
            UserDefaults.standard.set(selectedVoiceIDByEngine, forKey: Keys.voiceIDs)
        }
    }

    var playbackSpeed: Double {
        didSet {
            let clamped = min(max(playbackSpeed, 0.75), 2.5)
            if clamped != playbackSpeed {
                playbackSpeed = clamped
            }
            UserDefaults.standard.set(clamped, forKey: Keys.playbackSpeed)
            previewTimePitch?.rate = Float(clamped)
        }
    }

    var speechSettings: SpeechSettings {
        didSet {
            if let data = try? JSONEncoder().encode(speechSettings) {
                UserDefaults.standard.set(data, forKey: Keys.speechSettings)
            }
        }
    }

    var readerPreferences: ReaderPreferences {
        didSet {
            if let data = try? JSONEncoder().encode(readerPreferences) {
                UserDefaults.standard.set(data, forKey: Keys.readerPreferences)
            }
        }
    }

    private(set) var kokoroState: EngineState = .notInstalled
    private(set) var pocketState: EngineState = .notInstalled
    private(set) var appleState: EngineState = .ready
    private(set) var isAppleIntelligenceAvailable: Bool = FoundationModelsMathVerbalizer.isModelAvailable

    private(set) var kokoroVoices: [VoiceInfo] = []
    private(set) var pocketVoices: [VoiceInfo] = []
    private(set) var appleVoices: [VoiceInfo] = []
    private(set) var availableVoices: [VoiceInfo] = []

    private(set) var isDownloadingKokoro = false
    private(set) var isDownloadingPocket = false
    var isDownloadingModel: Bool { isDownloadingKokoro || isDownloadingPocket }

    var downloadError: String?
    private(set) var downloadErrorByEngine: [VoiceEngineChoice: String] = [:]

    private(set) var isSynthesizingPreview = false
    private(set) var isPreviewingVoice = false
    private(set) var previewTarget: (engine: VoiceEngineChoice, voiceID: String)?
    var previewError: String?

    private var previewGeneration = UUID()
    private var previewTask: Task<Void, Never>?
    private var previewAudioEngine: AVAudioEngine?
    private var previewPlayerNode: AVAudioPlayerNode?
    private var previewTimePitch: AVAudioUnitTimePitch?

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let baseDir = appSupport.appendingPathComponent("PaperVoice", isDirectory: true)
        let kokoroDir = baseDir.appendingPathComponent("KokoroModel", isDirectory: true)
        let pocketDir = baseDir.appendingPathComponent("PocketModel", isDirectory: true)
        try? FileManager.default.createDirectory(at: kokoroDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: pocketDir, withIntermediateDirectories: true)

        self.kokoroEngine = KokoroEngine(modelDirectory: kokoroDir)
        self.pocketEngine = PocketEngine(modelDirectory: pocketDir)
        self.appleEngine = AppleSpeechEngine()

        if let rawEngine = UserDefaults.standard.string(forKey: Keys.engineChoice),
           let choice = VoiceEngineChoice(rawValue: rawEngine) {
            self.selectedEngineChoice = choice
        } else {
            self.selectedEngineChoice = .kokoro
        }

        self.selectedVoiceIDByEngine = UserDefaults.standard.dictionary(forKey: Keys.voiceIDs) as? [String: String] ?? [:]

        let storedSpeed = UserDefaults.standard.double(forKey: Keys.playbackSpeed)
        self.playbackSpeed = storedSpeed > 0 ? min(max(storedSpeed, 0.75), 2.5) : 1.0

        if let data = UserDefaults.standard.data(forKey: Keys.speechSettings),
           let decoded = try? JSONDecoder().decode(SpeechSettings.self, from: data) {
            self.speechSettings = decoded
        } else {
            self.speechSettings = SpeechSettings()
        }

        if let data = UserDefaults.standard.data(forKey: Keys.readerPreferences),
           let decoded = try? JSONDecoder().decode(ReaderPreferences.self, from: data) {
            self.readerPreferences = decoded
        } else {
            self.readerPreferences = ReaderPreferences()
        }

        Task {
            await refreshStates()
        }
    }

    var activeConfiguredEngine: any SpeechEngine {
        engine(for: selectedEngineChoice)
    }

    var selectedEngineState: EngineState {
        state(for: selectedEngineChoice)
    }

    var selectedVoiceID: String {
        get {
            let engineID = activeConfiguredEngine.id
            return selectedVoiceIDByEngine[engineID] ?? availableVoices.first?.id ?? ""
        }
        set {
            let engineID = activeConfiguredEngine.id
            selectedVoiceIDByEngine[engineID] = newValue
        }
    }

    func engine(for choice: VoiceEngineChoice) -> any SpeechEngine {
        switch choice {
        case .kokoro: kokoroEngine
        case .pocket: pocketEngine
        case .apple: appleEngine
        }
    }

    func state(for choice: VoiceEngineChoice) -> EngineState {
        switch choice {
        case .kokoro: kokoroState
        case .pocket: pocketState
        case .apple: appleState
        }
    }

    func voices(for choice: VoiceEngineChoice) -> [VoiceInfo] {
        switch choice {
        case .kokoro: kokoroVoices
        case .pocket: pocketVoices
        case .apple: appleVoices
        }
    }

    func selectedVoiceID(for choice: VoiceEngineChoice) -> String {
        let eng = engine(for: choice)
        let list = voices(for: choice)
        if let saved = selectedVoiceIDByEngine[eng.id], list.contains(where: { $0.id == saved }) {
            return saved
        }
        return list.first?.id ?? ""
    }

    func estimatedDownloadSize(for choice: VoiceEngineChoice) -> String? {
        switch choice {
        case .kokoro: "~294 MB"
        case .pocket: PocketEngine.estimatedDownloadSize
        case .apple: nil
        }
    }

    func isDownloading(for choice: VoiceEngineChoice) -> Bool {
        switch choice {
        case .kokoro: isDownloadingKokoro
        case .pocket: isDownloadingPocket
        case .apple: false
        }
    }

    func downloadError(for choice: VoiceEngineChoice) -> String? {
        downloadErrorByEngine[choice]
    }

    func selectVoice(engine choice: VoiceEngineChoice, voiceID: String) {
        let eng = engine(for: choice)
        selectedVoiceIDByEngine[eng.id] = voiceID
        if selectedEngineChoice != choice {
            selectedEngineChoice = choice
        }
    }

    func refreshStates() async {
        async let kStateTask = kokoroEngine.state()
        async let pStateTask = pocketEngine.state()
        async let aStateTask = appleEngine.state()

        let (kState, pState, aState) = await (kStateTask, pStateTask, aStateTask)
        if !isDownloadingKokoro {
            kokoroState = kState
        }
        if !isDownloadingPocket {
            pocketState = pState
        }
        appleState = aState
        isAppleIntelligenceAvailable = FoundationModelsMathVerbalizer.isModelAvailable
        await refreshVoices()
    }

    func refreshVoices() async {
        async let kVoicesTask = kokoroEngine.voices()
        async let pVoicesTask = pocketEngine.voices()
        async let aVoicesTask = appleEngine.voices()

        let (kVoices, pVoices, aVoices) = await (kVoicesTask, pVoicesTask, aVoicesTask)
        kokoroVoices = kVoices
        pocketVoices = pVoices
        appleVoices = aVoices

        for (choice, list) in [
            (VoiceEngineChoice.kokoro, kVoices),
            (VoiceEngineChoice.pocket, pVoices),
            (VoiceEngineChoice.apple, aVoices),
        ] {
            let engineID = engine(for: choice).id
            if let first = list.first, selectedVoiceIDByEngine[engineID] == nil {
                selectedVoiceIDByEngine[engineID] = first.id
            }
        }

        availableVoices = voices(for: selectedEngineChoice)
    }

    func downloadKokoroModel() async {
        guard !isDownloadingKokoro else { return }
        isDownloadingKokoro = true
        downloadError = nil
        downloadErrorByEngine[.kokoro] = nil
        kokoroState = .downloading(progress: 0)

        do {
            try await kokoroEngine.prepare { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.kokoroState = .downloading(progress: progress)
                }
            }
            isDownloadingKokoro = false
            await refreshStates()
        } catch {
            isDownloadingKokoro = false
            downloadError = error.localizedDescription
            downloadErrorByEngine[.kokoro] = error.localizedDescription
            await refreshStates()
        }
    }

    func downloadPocketModel() async {
        guard !isDownloadingPocket else { return }
        isDownloadingPocket = true
        downloadError = nil
        downloadErrorByEngine[.pocket] = nil
        pocketState = .downloading(progress: 0)

        do {
            try await pocketEngine.prepare { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.pocketState = .downloading(progress: progress)
                }
            }
            isDownloadingPocket = false
            await refreshStates()
        } catch {
            isDownloadingPocket = false
            downloadError = error.localizedDescription
            downloadErrorByEngine[.pocket] = error.localizedDescription
            await refreshStates()
        }
    }

    func downloadModel(for choice: VoiceEngineChoice) async {
        switch choice {
        case .kokoro: await downloadKokoroModel()
        case .pocket: await downloadPocketModel()
        case .apple: break
        }
    }

    func resolvePlaybackEngine() async -> (engine: any SpeechEngine, voiceID: String, isFallback: Bool) {
        async let kStateTask = kokoroEngine.state()
        async let pStateTask = pocketEngine.state()
        let (kState, pState) = await (kStateTask, pStateTask)

        if !isDownloadingKokoro {
            kokoroState = kState
        }
        if !isDownloadingPocket {
            pocketState = pState
        }

        let engine: any SpeechEngine
        let isFallback: Bool
        switch selectedEngineChoice {
        case .pocket:
            if case .ready = pState {
                engine = pocketEngine
                isFallback = false
            } else if case .ready = kState {
                engine = kokoroEngine
                isFallback = true
            } else {
                engine = appleEngine
                isFallback = true
            }
        case .kokoro:
            if case .ready = kState {
                engine = kokoroEngine
                isFallback = false
            } else {
                engine = appleEngine
                isFallback = true
            }
        case .apple:
            engine = appleEngine
            isFallback = false
        }

        let voices = await engine.voices()
        let savedID = selectedVoiceIDByEngine[engine.id]
        let voiceID: String
        if let savedID, voices.contains(where: { $0.id == savedID }) {
            voiceID = savedID
        } else {
            voiceID = voices.first?.id ?? ""
        }

        return (engine, voiceID, isFallback)
    }

    // MARK: - Voice Preview

    func previewVoice(engine choice: VoiceEngineChoice? = nil, voiceID: String? = nil) {
        let targetChoice = choice ?? selectedEngineChoice
        let targetVoiceID = voiceID ?? selectedVoiceID(for: targetChoice)

        if (isPreviewingVoice || isSynthesizingPreview),
           previewTarget?.engine == targetChoice,
           previewTarget?.voiceID == targetVoiceID {
            stopPreview()
            return
        }

        stopPreview()
        previewError = nil

        guard case .ready = state(for: targetChoice) else {
            previewError = "Download the \(targetChoice.displayName) model first to preview this voice."
            return
        }

        let generation = UUID()
        previewGeneration = generation
        previewTarget = (targetChoice, targetVoiceID)
        isSynthesizingPreview = true

        let targetEngine = engine(for: targetChoice)
        let speed = playbackSpeed

        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let sampleSentence = "PaperVoice reads scientific papers naturally on your device."
                let audio = try await targetEngine.synthesize(sampleSentence, voiceID: targetVoiceID, speed: 1.0)
                guard !Task.isCancelled, self.previewGeneration == generation else { return }

                let sampleRate = audio.sampleRate > 0 ? audio.sampleRate : 24_000
                let samples = AudioTrim.trimSilence(audio.samples, sampleRate: sampleRate)
                guard !samples.isEmpty else {
                    self.isSynthesizingPreview = false
                    self.previewTarget = nil
                    return
                }

                try self.playPreviewSamples(samples, sampleRate: sampleRate, speed: speed, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                guard self.previewGeneration == generation else { return }
                self.isSynthesizingPreview = false
                self.isPreviewingVoice = false
                self.previewTarget = nil
                self.previewError = error.localizedDescription
            }
        }
    }

    func stopPreview() {
        previewGeneration = UUID()
        previewTask?.cancel()
        previewTask = nil
        previewPlayerNode?.stop()
        previewAudioEngine?.stop()
        previewAudioEngine = nil
        previewPlayerNode = nil
        previewTimePitch = nil
        isSynthesizingPreview = false
        isPreviewingVoice = false
        previewTarget = nil
    }

    private func playPreviewSamples(
        _ samples: [Float],
        sampleRate: Double,
        speed: Double,
        generation: UUID
    ) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [])
        try session.setActive(true)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw NeuralTTSError.synthesisFailed("Unable to allocate preview audio buffer.")
        }

        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let channel = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    channel.update(from: base, count: samples.count)
                }
            }
        }

        let audioEngine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.rate = Float(min(max(speed, 0.75), 2.5))

        audioEngine.attach(player)
        audioEngine.attach(timePitch)
        audioEngine.connect(player, to: timePitch, format: format)
        audioEngine.connect(timePitch, to: audioEngine.mainMixerNode, format: format)

        try audioEngine.start()

        self.previewAudioEngine = audioEngine
        self.previewPlayerNode = player
        self.previewTimePitch = timePitch
        self.isSynthesizingPreview = false
        self.isPreviewingVoice = true

        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.previewGeneration == generation else { return }
                self.stopPreview()
            }
        }
        player.play()
    }
}
