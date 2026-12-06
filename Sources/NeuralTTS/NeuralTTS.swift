// NeuralTTS module — KokoroEngine, PocketEngine, AppleSpeechEngine, Lexicon, AcronymPhonemes, and TextChunker.

import Foundation

/// Selectable on-device speech engine.
public enum VoiceEngineChoice: String, CaseIterable, Codable, Sendable, Identifiable {
    case kokoro
    case pocket
    case apple

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .kokoro: "Kokoro Neural"
        case .pocket: "Pocket TTS"
        case .apple: "Apple System"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = VoiceEngineChoice(rawValue: raw) ?? .kokoro
    }
}
