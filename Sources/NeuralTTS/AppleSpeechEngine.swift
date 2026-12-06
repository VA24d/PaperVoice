import AVFoundation
import Foundation
import PaperModel

/// On-device fallback speech engine backed by `AVSpeechSynthesizer.write(_:toBufferCallback:)`.
public final class AppleSpeechEngine: SpeechEngine {
    public let id = "apple"
    public let displayName = "Apple Speech"

    private let lexicon: Lexicon
    private let worker = AppleSpeechWorker()

    public init(lexicon: Lexicon = .default) {
        self.lexicon = lexicon
    }

    public func state() async -> EngineState {
        .ready
    }

    public func prepare(progress: @Sendable @escaping (Double) -> Void) async throws {
        progress(1.0)
    }

    public func voices() async -> [VoiceInfo] {
        Self.availableEnglishVoices()
    }

    public func synthesize(_ text: String, voiceID: String, speed: Double) async throws -> SynthesizedAudio {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return SynthesizedAudio(samples: [], sampleRate: 22_050)
        }
        let preparedText = lexicon.apply(to: trimmed)
        return try await worker.synthesize(preparedText, voiceID: voiceID, speed: speed)
    }

    static func availableEnglishVoices() -> [VoiceInfo] {
        let englishVoices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix("en") }
            // Drop novelty voices (Albert, Bells, Bubbles, Whisper, ...): unusable for long reading.
            .filter { !$0.voiceTraits.contains(.isNoveltyVoice) }

        let ranked = englishVoices.sorted { lhs, rhs in
            let lhsRank = qualityRank(lhs.quality)
            let rhsRank = qualityRank(rhs.quality)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            // Within a quality tier: full-size voices before "compact" ones, US English before others.
            let lhsCompact = lhs.identifier.contains("compact"), rhsCompact = rhs.identifier.contains("compact")
            if lhsCompact != rhsCompact { return !lhsCompact }
            let lhsUS = lhs.language == "en-US", rhsUS = rhs.language == "en-US"
            if lhsUS != rhsUS { return lhsUS }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.identifier < rhs.identifier
        }

        return ranked.map { voice in
            VoiceInfo(
                id: voice.identifier,
                name: "\(voice.name) (\(voice.language))",
                language: voice.language,
                quality: qualityLabel(voice.quality)
            )
        }
    }

    private static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: return 0
        case .enhanced: return 1
        case .default: return 2
        @unknown default: return 3
        }
    }

    private static func qualityLabel(_ quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium: return "premium"
        case .enhanced: return "enhanced"
        case .default: return "default"
        @unknown default: return "default"
        }
    }

    static func utteranceRate(forSpeed speed: Double) -> Float {
        let clamped = min(max(speed, 0.5), 2.5)
        let minRate = AVSpeechUtteranceMinimumSpeechRate
        let defaultRate = AVSpeechUtteranceDefaultSpeechRate
        let maxRate = AVSpeechUtteranceMaximumSpeechRate

        if clamped <= 1.0 {
            let t = Float((clamped - 0.5) / 0.5)
            return minRate + t * (defaultRate - minRate)
        } else {
            let t = Float((clamped - 1.0) / 1.5)
            return defaultRate + t * (maxRate - defaultRate)
        }
    }
}

private actor AppleSpeechWorker {
    func synthesize(_ text: String, voiceID: String, speed: Double) async throws -> SynthesizedAudio {
        try Task.checkCancellation()

        let utterance = AVSpeechUtterance(string: AcronymPhonemes.join(text).text)  // "L L M" -> "LLM": Apple reads it as quick letters
        utterance.rate = AppleSpeechEngine.utteranceRate(forSpeed: speed)

        if !voiceID.isEmpty, let matched = AVSpeechSynthesisVoice(identifier: voiceID) {
            utterance.voice = matched
        } else {
            let fallbackID = AppleSpeechEngine.availableEnglishVoices().first?.id
            if let fallbackID, let matched = AVSpeechSynthesisVoice(identifier: fallbackID) {
                utterance.voice = matched
            } else {
                utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
            }
        }

        let session = AppleSynthesisSession()
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = session

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(synthesizer: synthesizer, continuation: continuation)
                synthesizer.write(utterance) { buffer in
                    session.handleBuffer(buffer)
                }
            }
        } onCancel: {
            session.cancel()
        }
    }
}

private final class AppleSynthesisSession: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate: Double = 22_050
    private var continuation: CheckedContinuation<SynthesizedAudio, Error>?
    private var synthesizer: AVSpeechSynthesizer?
    private var completed = false

    func start(synthesizer: AVSpeechSynthesizer, continuation: CheckedContinuation<SynthesizedAudio, Error>) {
        lock.lock()
        self.synthesizer = synthesizer
        self.continuation = continuation
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let synth = synthesizer
        lock.unlock()
        synth?.stopSpeaking(at: .immediate)
        finish(with: .failure(CancellationError()))
    }

    func handleBuffer(_ buffer: AVAudioBuffer) {
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        if pcm.frameLength == 0 {
            completeSuccess()
            return
        }

        let extracted = Self.extractMonoFloatSamples(from: pcm)
        let rate = pcm.format.sampleRate
        lock.lock()
        if !completed {
            if rate > 0 {
                sampleRate = rate
            }
            samples.append(contentsOf: extracted)
        }
        lock.unlock()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completeSuccess()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(with: .failure(CancellationError()))
    }

    private func completeSuccess() {
        lock.lock()
        let audio: SynthesizedAudio? = completed ? nil : SynthesizedAudio(samples: samples, sampleRate: sampleRate)
        lock.unlock()
        if let audio {
            finish(with: .success(audio))
        }
    }

    private func finish(with result: Result<SynthesizedAudio, Error>) {
        lock.lock()
        let cont: CheckedContinuation<SynthesizedAudio, Error>?
        if completed {
            cont = nil
        } else {
            completed = true
            synthesizer?.delegate = nil
            synthesizer = nil
            cont = continuation
            continuation = nil
        }
        lock.unlock()
        cont?.resume(with: result)
    }

    private static func extractMonoFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        let channels = max(1, Int(buffer.format.channelCount))
        guard frames > 0 else { return [] }

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let channelData = buffer.floatChannelData else { return [] }
            if channels == 1 {
                return Array(UnsafeBufferPointer(start: channelData[0], count: frames))
            }
            var mono = [Float](repeating: 0, count: frames)
            let inv = 1.0 / Float(channels)
            for ch in 0..<channels {
                let ptr = channelData[ch]
                for i in 0..<frames {
                    mono[i] += ptr[i] * inv
                }
            }
            return mono

        case .pcmFormatInt16:
            guard let channelData = buffer.int16ChannelData else { return [] }
            var mono = [Float](repeating: 0, count: frames)
            let scale = 1.0 / Float(Int16.max)
            let inv = scale / Float(channels)
            for ch in 0..<channels {
                let ptr = channelData[ch]
                for i in 0..<frames {
                    mono[i] += Float(ptr[i]) * inv
                }
            }
            return mono

        case .pcmFormatInt32:
            guard let channelData = buffer.int32ChannelData else { return [] }
            var mono = [Float](repeating: 0, count: frames)
            let scale = 1.0 / Float(Int32.max)
            let inv = scale / Float(channels)
            for ch in 0..<channels {
                let ptr = channelData[ch]
                for i in 0..<frames {
                    mono[i] += Float(ptr[i]) * inv
                }
            }
            return mono

        default:
            return []
        }
    }
}
