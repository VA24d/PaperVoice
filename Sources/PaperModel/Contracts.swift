import Foundation

// MARK: - Import

public enum ImportError: Error, Sendable, Equatable {
    case notArxiv
    case htmlUnavailable(String)
    case network(String)
    case unreadablePDF
    case parse(String)
}

/// Turns a PDF into a `Paper`. Images are written into `assetsDir` (the paper folder);
/// paths in the returned `Paper` are relative to it (e.g. "img/fig1.png").
public protocol PaperImporter: Sendable {
    func importPaper(pdfURL: URL, assetsDir: URL) async throws -> Paper
}

// MARK: - Speech script

/// Position inside a block's text: inline index + Character offset into `Inline.displayText`.
/// For list blocks, `item` selects the list item. For table blocks, `row` selects the row (nil = caption).
public struct TextPosition: Codable, Sendable, Hashable {
    public var item: Int?
    public var row: Int?
    public var inline: Int
    public var offset: Int
    public init(item: Int? = nil, row: Int? = nil, inline: Int, offset: Int) {
        self.item = item; self.row = row; self.inline = inline; self.offset = offset
    }
}

public enum UtteranceKind: String, Codable, Sendable, Hashable {
    case heading, body, equation, table, caption, footnote, listItem, code, reference
}

/// One sentence-sized chunk to synthesize, mapped back to the reader for highlighting.
public struct Utterance: Codable, Sendable, Hashable, Identifiable {
    /// Index in the script, 0-based. Stable for a given paper + settings.
    public var id: Int
    public var blockID: String
    public var kind: UtteranceKind
    /// What the engine speaks (normalized: citations dropped, abbreviations expanded, math verbalized).
    public var spokenText: String
    /// Highlight range in the reader. nil = highlight whole block.
    public var start: TextPosition?
    public var end: TextPosition?
    /// Silence after this utterance, seconds (longer after headings/paragraph ends).
    public var pauseAfter: Double
    public init(id: Int, blockID: String, kind: UtteranceKind, spokenText: String,
                start: TextPosition? = nil, end: TextPosition? = nil, pauseAfter: Double = 0.15) {
        self.id = id; self.blockID = blockID; self.kind = kind; self.spokenText = spokenText
        self.start = start; self.end = end; self.pauseAfter = pauseAfter
    }
}

public enum TableReadingMode: String, Codable, Sendable, CaseIterable {
    /// "Table 1: <caption>"
    case captionOnly
    /// Caption, then a one- or two-sentence summary of what the table shows (needs a TableSummarizer;
    /// falls back to captionOnly without one).
    case summary
    /// Caption, then every body row.
    case rowByRow
}

public enum FormulaReadingMode: String, Codable, Sendable, CaseIterable {
    /// Read the symbols: "L sub SFT equals minus 1 over n ..."
    case literal
    /// Say what the formula means in plain words (needs a MathVerbalizer; falls back to literal).
    case explain
}

public struct SpeechSettings: Codable, Sendable, Hashable {
    public var skipCitations = true
    public var readFootnotes = false
    public var readReferences = false
    public var readAppendix = false
    public var readAcknowledgements = false
    public var readFigureCaptions = true
    public var readCode = false
    public var tableMode: TableReadingMode = .summary
    public var formulaMode: FormulaReadingMode = .explain
    /// Say abbreviations the paper defines as words: "VD" is read "vulnerability detection".
    public var expandAbbreviations = true
    public init() {}

    // Tolerant decoding: settings saved by an older build (missing keys) keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SpeechSettings()
        skipCitations = try c.decodeIfPresent(Bool.self, forKey: .skipCitations) ?? d.skipCitations
        readFootnotes = try c.decodeIfPresent(Bool.self, forKey: .readFootnotes) ?? d.readFootnotes
        readReferences = try c.decodeIfPresent(Bool.self, forKey: .readReferences) ?? d.readReferences
        readAppendix = try c.decodeIfPresent(Bool.self, forKey: .readAppendix) ?? d.readAppendix
        readAcknowledgements = try c.decodeIfPresent(Bool.self, forKey: .readAcknowledgements) ?? d.readAcknowledgements
        readFigureCaptions = try c.decodeIfPresent(Bool.self, forKey: .readFigureCaptions) ?? d.readFigureCaptions
        readCode = try c.decodeIfPresent(Bool.self, forKey: .readCode) ?? d.readCode
        tableMode = (try? c.decodeIfPresent(TableReadingMode.self, forKey: .tableMode)) ?? d.tableMode
        formulaMode = (try? c.decodeIfPresent(FormulaReadingMode.self, forKey: .formulaMode)) ?? d.formulaMode
        expandAbbreviations = try c.decodeIfPresent(Bool.self, forKey: .expandAbbreviations) ?? d.expandAbbreviations
    }
}

/// Optional natural-language rewriter for math (e.g. Apple Foundation Models). Must be fast-failing:
/// return nil when unavailable so rule-based verbalization is used.
/// In `.explain` mode it returns what the formula means ("The SFT loss is the average negative
/// log-probability of the valid reasoning, over the n training samples."), not a symbol-by-symbol read.
public protocol MathVerbalizer: Sendable {
    func verbalize(latex: String, context: String) async -> String?
}

/// Optional table summarizer (e.g. Apple Foundation Models): one or two spoken sentences saying what the
/// table shows ("R2Vul has the best macro F1 at every model size, up to 81.5 with the 7B model.").
/// Return nil when unavailable; the script then reads the caption only.
public protocol TableSummarizer: Sendable {
    func summarize(table: Table, context: String) async -> String?
}

// MARK: - TTS engine

public struct VoiceInfo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var language: String
    public var quality: String   // "neural", "premium", "enhanced", "default"
    public init(id: String, name: String, language: String, quality: String) {
        self.id = id; self.name = name; self.language = language; self.quality = quality
    }
}

/// Mono PCM float audio.
public struct SynthesizedAudio: Sendable {
    public var samples: [Float]
    public var sampleRate: Double
    public init(samples: [Float], sampleRate: Double) { self.samples = samples; self.sampleRate = sampleRate }
    public var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
}

public enum EngineState: Sendable, Equatable {
    case notInstalled            // model must be downloaded
    case downloading(progress: Double)
    case ready
    case unavailable(String)     // device unsupported, etc.
}

/// A text-to-speech engine that renders text to PCM. Playback, queueing, speed-up and
/// lock-screen controls are done by the app's PlaybackController, not the engine.
public protocol SpeechEngine: AnyObject, Sendable {
    var id: String { get }
    var displayName: String { get }
    func state() async -> EngineState
    /// Download / load model. Reports progress 0...1.
    func prepare(progress: @Sendable @escaping (Double) -> Void) async throws
    func voices() async -> [VoiceInfo]
    /// speed: 1.0 = normal. Engines that cannot change rate natively may ignore it (player time-stretches).
    func synthesize(_ text: String, voiceID: String, speed: Double) async throws -> SynthesizedAudio
}
