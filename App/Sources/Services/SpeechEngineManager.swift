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
    private(set) var appleState: EngineState = .ready
    private(set) var isAppleIntelligenceAvailable: Bool = FoundationModelsMathVerbalizer.isModelAvailable
    private(set) var availableVoices: [VoiceInfo] = []
    private(set) var isDownloadingModel = false
    var downloadError: String?

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let modelDir = appSupport
            .appendingPathComponent("PaperVoice", isDirectory: true)
            .appendingPathComponent("KokoroModel", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)

        self.kokoroEngine = KokoroEngine(modelDirectory: modelDir)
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
        switch selectedEngineChoice {
        case .kokoro: kokoroEngine
        case .apple: appleEngine
        }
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

    func refreshStates() async {
        let kState = await kokoroEngine.state()
        let aState = await appleEngine.state()
        if !isDownloadingModel {
            kokoroState = kState
        }
        appleState = aState
        isAppleIntelligenceAvailable = FoundationModelsMathVerbalizer.isModelAvailable
        await refreshVoices()
    }

    func refreshVoices() async {
        let engine = activeConfiguredEngine
        let voices = await engine.voices()
        availableVoices = voices
        if let first = voices.first, selectedVoiceIDByEngine[engine.id] == nil {
            selectedVoiceIDByEngine[engine.id] = first.id
        }
    }

    func downloadKokoroModel() async {
        guard !isDownloadingModel else { return }
        isDownloadingModel = true
        downloadError = nil
        kokoroState = .downloading(progress: 0)

        do {
            try await kokoroEngine.prepare { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.kokoroState = .downloading(progress: progress)
                }
            }
            isDownloadingModel = false
            await refreshStates()
        } catch {
            isDownloadingModel = false
            downloadError = error.localizedDescription
            await refreshStates()
        }
    }

    func resolvePlaybackEngine() async -> (engine: any SpeechEngine, voiceID: String, isFallback: Bool) {
        let kState = await kokoroEngine.state()
        if !isDownloadingModel {
            kokoroState = kState
        }

        let engine: any SpeechEngine
        let isFallback: Bool
        if selectedEngineChoice == .kokoro {
            if case .ready = kState {
                engine = kokoroEngine
                isFallback = false
            } else {
                engine = appleEngine
                isFallback = true
            }
        } else {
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
}
