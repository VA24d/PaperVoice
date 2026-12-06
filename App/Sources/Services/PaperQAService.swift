import AVFoundation
import Foundation
import GeminiClient
import NeuralTTS
import Observation
import PaperModel
import PaperQA
import SpeechScript

#if canImport(FoundationModels)
import FoundationModels
#endif

enum QARole: String, Codable, Sendable {
    case user
    case assistant
}

struct QAMessage: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let role: QARole
    var text: String
    var sources: [CitationSource]
    var isExtractiveFallback: Bool
    var unavailableReason: String?
    var pinnedBlockLabel: String?
    /// Web pages used by Gemini's Google Search grounding.
    var webSources: [WebSource] = []
    /// Set on Gemini failures so the UI can offer "Use on-device instead".
    var offersOnDeviceRetry: Bool = false
    /// e.g. "Gemini 2.5 Flash"; nil for on-device answers.
    var engineLabel: String?
    let createdAt: Date

    // Runtime-only streaming state; omitted from persistence.
    var isStreaming: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, role, text, sources, isExtractiveFallback, unavailableReason, pinnedBlockLabel, webSources, offersOnDeviceRetry, engineLabel, createdAt
    }

    init(
        id: UUID = UUID(),
        role: QARole,
        text: String,
        sources: [CitationSource] = [],
        isExtractiveFallback: Bool = false,
        unavailableReason: String? = nil,
        pinnedBlockLabel: String? = nil,
        webSources: [WebSource] = [],
        offersOnDeviceRetry: Bool = false,
        engineLabel: String? = nil,
        createdAt: Date = .now,
        isStreaming: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.sources = sources
        self.isExtractiveFallback = isExtractiveFallback
        self.unavailableReason = unavailableReason
        self.pinnedBlockLabel = pinnedBlockLabel
        self.webSources = webSources
        self.offersOnDeviceRetry = offersOnDeviceRetry
        self.engineLabel = engineLabel
        self.createdAt = createdAt
        self.isStreaming = isStreaming
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        role = try c.decode(QARole.self, forKey: .role)
        text = try c.decode(String.self, forKey: .text)
        sources = try c.decodeIfPresent([CitationSource].self, forKey: .sources) ?? []
        isExtractiveFallback = try c.decodeIfPresent(Bool.self, forKey: .isExtractiveFallback) ?? false
        unavailableReason = try c.decodeIfPresent(String.self, forKey: .unavailableReason)
        pinnedBlockLabel = try c.decodeIfPresent(String.self, forKey: .pinnedBlockLabel)
        webSources = try c.decodeIfPresent([WebSource].self, forKey: .webSources) ?? []
        offersOnDeviceRetry = try c.decodeIfPresent(Bool.self, forKey: .offersOnDeviceRetry) ?? false
        engineLabel = try c.decodeIfPresent(String.self, forKey: .engineLabel)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        isStreaming = false
    }
}

enum ModelAvailabilityState: Equatable, Sendable {
    case available
    case unavailable(String)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    var reasonText: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

@Observable
@MainActor
final class PaperQAService {
    static let starterQuestions: [String] = [
        "What is the main contribution?",
        "What problem does this paper solve?",
        "What method does it propose?",
        "What are the main results?",
        "What are the limitations?",
        "Explain the key equation",
    ]

    let paper: Paper
    let paperDirectory: URL

    private(set) var messages: [QAMessage] = []
    private(set) var isGenerating: Bool = false
    private(set) var availabilityState: ModelAvailabilityState
    private(set) var speakingMessageID: UUID?
    private(set) var isSynthesizingSpeech: Bool = false
    var speechError: String?

    private let qaFileURL: URL
    private let retriever: Retriever
    private var generationTask: Task<Void, Never>?
    /// Whole-paper passages for Gemini, chunked lazily (larger than the on-device BM25 chunks).
    @ObservationIgnored private lazy var geminiChunks: [PaperChunk] = GeminiContextBuilder.chunker.chunk(paper: paper)
    @ObservationIgnored private var lastQuestion: (text: String, pinned: Block?)?

    // Dedicated audio player for Q&A answers so paper playback position is untouched.
    private let answerAudioEngine = AVAudioEngine()
    private let answerPlayerNode = AVAudioPlayerNode()
    private let answerTimePitch = AVAudioUnitTimePitch()
    private var isAudioGraphAttached = false
    private var configuredSampleRate: Double?
    private var speechTask: Task<Void, Never>?
    private var speechGeneration = UUID()
    private var wasPaperPlayingBeforeSpeech = false
    private weak var pausedPlaybackController: PlaybackController?

    init(paper: Paper, paperDirectory: URL) {
        self.paper = paper
        self.paperDirectory = paperDirectory
        self.qaFileURL = paperDirectory.appendingPathComponent("qa.json")
        self.retriever = Retriever(paper: paper)
        self.availabilityState = Self.checkModelAvailability()
        loadHistory()
    }

    func refreshAvailability() {
        availabilityState = Self.checkModelAvailability()
    }

    static func checkModelAvailability() -> ModelAvailabilityState {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return .unavailable("On-device Apple Intelligence is not supported on this device.")
                case .appleIntelligenceNotEnabled:
                    return .unavailable("Apple Intelligence is turned off in Settings.")
                case .modelNotReady:
                    return .unavailable("The on-device language model is not downloaded or still preparing.")
                @unknown default:
                    return .unavailable("The on-device language model is currently unavailable.")
                }
            }
        }
        #endif
        return .unavailable("Foundation Models requires iOS 26 or later.")
    }

    // MARK: - Question Answering

    func ask(question rawQuestion: String, pinnedBlock: Block? = nil, forceOnDevice: Bool = false) {
        let question = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }

        stopGenerating()
        refreshAvailability()

        let pinnedLabel = pinnedBlock.map(Self.blockDisplayLabel)
        let userMsg = QAMessage(
            role: .user,
            text: question,
            pinnedBlockLabel: pinnedLabel
        )
        let assistantID = UUID()
        let placeholder = QAMessage(
            id: assistantID,
            role: .assistant,
            text: "",
            sources: [],
            isStreaming: true
        )

        messages.append(userMsg)
        messages.append(placeholder)
        isGenerating = true
        persistHistory()

        lastQuestion = (question, pinnedBlock)
        let historyTurns = buildHistoryTurns(excludingLastCount: 2, limit: GeminiSettings.shared.isGeminiActive && !forceOnDevice ? 4 : 2)
        let retrieved = retrieveExcerpts(for: question, pinnedBlockID: pinnedBlock?.id)

        let settings = GeminiSettings.shared
        if settings.engine == .gemini && !forceOnDevice {
            generationTask = Task { [weak self] in
                guard let self else { return }
                await self.runGeminiGeneration(
                    assistantMessageID: assistantID,
                    question: question,
                    history: historyTurns,
                    pinnedBlockID: pinnedBlock?.id
                )
            }
            return
        }

        generationTask = Task { [weak self] in
            guard let self else { return }
            await self.runAnswerGeneration(
                assistantMessageID: assistantID,
                question: question,
                results: retrieved,
                history: historyTurns,
                pinnedBlockID: pinnedBlock?.id
            )
        }
    }

    /// Re-asks the last failed question with the on-device model (one time; the engine setting is unchanged).
    func retryOnDevice() {
        guard let last = lastQuestion else { return }
        stopGenerating()
        // Drop the failed Gemini exchange so the retry does not duplicate it.
        if messages.last?.role == .assistant, messages.last?.offersOnDeviceRetry == true {
            messages.removeLast()
            if messages.last?.role == .user { messages.removeLast() }
        }
        ask(question: last.text, pinnedBlock: last.pinned, forceOnDevice: true)
    }

    func stopGenerating() {
        generationTask?.cancel()
        generationTask = nil
        if let idx = messages.lastIndex(where: { $0.isStreaming }) {
            messages[idx].isStreaming = false
            if messages[idx].engineLabel != nil {
                // Gemini holds every passage as a candidate source while streaming; keep only the cited ones.
                messages[idx].sources = CitationParser.extractCitations(from: messages[idx].text, sources: messages[idx].sources)
            }
            if messages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.remove(at: idx)
            }
        }
        isGenerating = false
        persistHistory()
    }

    func clearConversation() {
        stopGenerating()
        stopSpeaking(resumePaperIfNeeded: false)
        messages.removeAll()
        try? FileManager.default.removeItem(at: qaFileURL)
    }

    private func retrieveExcerpts(for question: String, pinnedBlockID: String?, topK: Int = 8) -> [RetrievalResult] {
        var results = retriever.retrieve(query: question, topK: topK, pinnedBlockID: pinnedBlockID)

        // For broad overview starter questions, supplement with abstract/intro/conclusion or equations
        // only when BM25 found fewer than 3 chunks, so out-of-scope queries stay empty.
        let lower = question.lowercased()
        let overviewKeywords = ["contribution", "problem", "method", "approach", "results", "limitation", "overview", "summarize", "equation"]
        if results.count < 3 && overviewKeywords.contains(where: { lower.contains($0) }) {
            var seenIDs = Set(results.map(\.chunk.id))
            if lower.contains("equation") {
                for chunk in retriever.chunks where chunk.explicitTargetKeys.contains(where: { $0.hasPrefix("equation:") }) {
                    if seenIDs.insert(chunk.id).inserted {
                        results.append(RetrievalResult(chunk: chunk, score: 0.5))
                    }
                    if results.count >= 5 { break }
                }
            } else {
                for chunk in retriever.chunks.prefix(3) where seenIDs.insert(chunk.id).inserted {
                    results.append(RetrievalResult(chunk: chunk, score: 0.5))
                }
                for chunk in retriever.chunks.reversed().prefix(2) where seenIDs.insert(chunk.id).inserted {
                    results.append(RetrievalResult(chunk: chunk, score: 0.4))
                }
            }
        }
        return results
    }

    private func runAnswerGeneration(
        assistantMessageID: UUID,
        question: String,
        results: [RetrievalResult],
        history: [QAHistoryTurn],
        pinnedBlockID: String?
    ) async {
        defer {
            isGenerating = false
            generationTask = nil
            persistHistory()
        }

        guard availabilityState.isAvailable else {
            let reason = availabilityState.reasonText ?? "Apple Intelligence is unavailable."
            let fallback = makeExtractiveFallback(reason: reason, results: results, pinnedBlockID: pinnedBlockID)
            updateAssistantMessage(
                id: assistantMessageID,
                text: fallback.text,
                sources: fallback.sources,
                isExtractiveFallback: true,
                unavailableReason: reason,
                isStreaming: false
            )
            return
        }

        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            // Progressive context-window budgets to recover automatically from overflow errors.
            let attempts: [(maxExcerpts: Int, maxChars: Int, maxHistory: Int)] = [
                (6, 4_800, 2),
                (3, 2_800, 1),
                (2, 1_800, 1),
                (1, 1_100, 0),
            ]

            for attempt in attempts {
                guard !Task.isCancelled else { return }
                let builder = PromptBuilder(
                    maxContextCharacters: attempt.maxChars,
                    maxExcerpts: attempt.maxExcerpts,
                    maxHistoryExchanges: attempt.maxHistory,
                    maxHistoryCharacters: attempt.maxHistory == 0 ? 0 : 750
                )
                let built = builder.build(
                    paperTitle: paper.title,
                    authors: paper.authors,
                    question: question,
                    results: results,
                    history: history,
                    pinnedBlockID: pinnedBlockID
                )

                updateAssistantMessage(
                    id: assistantMessageID,
                    text: "",
                    sources: built.citations,
                    isExtractiveFallback: false,
                    unavailableReason: nil,
                    isStreaming: true
                )

                do {
                    let session = LanguageModelSession(instructions: built.instructions)
                    let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: 320)
                    let stream = session.streamResponse(to: built.prompt, options: options)

                    var latest = ""
                    for try await snapshot in stream {
                        if Task.isCancelled { return }
                        latest = snapshot.content
                        updateAssistantMessage(
                            id: assistantMessageID,
                            text: latest,
                            sources: built.citations,
                            isExtractiveFallback: false,
                            unavailableReason: nil,
                            isStreaming: true
                        )
                    }

                    let final: String
                    if built.citations.isEmpty {
                        final = latest
                            .replacingOccurrences(of: #"\s*\[\s*0\s*\]"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        final = latest.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if final.isEmpty {
                        let fallback = makeExtractiveFallback(
                            reason: "The model returned an empty response.",
                            results: results,
                            pinnedBlockID: pinnedBlockID
                        )
                        updateAssistantMessage(
                            id: assistantMessageID,
                            text: fallback.text,
                            sources: fallback.sources,
                            isExtractiveFallback: true,
                            unavailableReason: nil,
                            isStreaming: false
                        )
                    } else {
                        updateAssistantMessage(
                            id: assistantMessageID,
                            text: final,
                            sources: built.citations,
                            isExtractiveFallback: false,
                            unavailableReason: nil,
                            isStreaming: false
                        )
                    }
                    return
                } catch is CancellationError {
                    return
                } catch {
                    if Self.isContextWindowOverflow(error) && attempt != attempts.last! {
                        continue
                    }
                    let fallback = makeExtractiveFallback(
                        reason: "Unable to generate a full answer (\(error.localizedDescription)).",
                        results: results,
                        pinnedBlockID: pinnedBlockID
                    )
                    updateAssistantMessage(
                        id: assistantMessageID,
                        text: fallback.text,
                        sources: fallback.sources,
                        isExtractiveFallback: true,
                        unavailableReason: error.localizedDescription,
                        isStreaming: false
                    )
                    return
                }
            }
        }
        #endif
    }

    // MARK: - Gemini

    private func runGeminiGeneration(
        assistantMessageID: UUID,
        question: String,
        history: [QAHistoryTurn],
        pinnedBlockID: String?
    ) async {
        defer {
            isGenerating = false
            generationTask = nil
            persistHistory()
        }
        let settings = GeminiSettings.shared
        let model = settings.resolvedModel
        let label = settings.webSearch ? "\(model.displayName) + Web" : model.displayName

        func fail(_ error: GeminiError) {
            guard let idx = messages.firstIndex(where: { $0.id == assistantMessageID }) else { return }
            messages[idx].text = error.friendlyMessage
            messages[idx].sources = []
            messages[idx].webSources = []
            messages[idx].unavailableReason = error.friendlyMessage
            messages[idx].offersOnDeviceRetry = error.offersOnDeviceFallback
            messages[idx].engineLabel = label
            messages[idx].isStreaming = false
        }

        guard let key = settings.apiKey else { fail(.missingKey); return }

        let plan = GeminiContextBuilder(
            characterBudget: GeminiModelCatalog.contextCharacterBudget(inputTokenLimit: model.inputTokenLimit),
            webSearch: settings.webSearch
        ).plan(
            paper: paper,
            chunks: geminiChunks,
            question: question,
            history: history,
            pinnedBlockID: pinnedBlockID,
            fallbackResults: { [self] in retrieveExcerpts(for: question, pinnedBlockID: pinnedBlockID, topK: 60) }
        )

        if let idx = messages.firstIndex(where: { $0.id == assistantMessageID }) {
            messages[idx].sources = plan.citations
            messages[idx].engineLabel = label
        }

        let client = GeminiClient(apiKey: key)
        var latest = GeminiAnswerAccumulator()
        do {
            for try await acc in client.streamAnswer(
                modelID: model.id, instructions: plan.instructions, contents: plan.contents, webSearch: settings.webSearch
            ) {
                if Task.isCancelled { return }
                latest = acc
                if let idx = messages.firstIndex(where: { $0.id == assistantMessageID }) {
                    messages[idx].text = acc.text
                    messages[idx].webSources = acc.webSources
                }
            }
        } catch is CancellationError {
            return
        } catch let e as GeminiError {
            fail(e)
            return
        } catch {
            fail(.http(status: 0, message: error.localizedDescription))
            return
        }

        guard !Task.isCancelled, let idx = messages.firstIndex(where: { $0.id == assistantMessageID }) else { return }
        let finalText = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
        messages[idx].text = finalText
        // Keep only cited passages so qa.json stays small even though every passage was sendable.
        messages[idx].sources = GeminiContextBuilder.citedSources(in: finalText, from: plan.citations)
        messages[idx].webSources = latest.webSources
        messages[idx].isStreaming = false
    }

    private func makeExtractiveFallback(
        reason: String,
        results: [RetrievalResult],
        pinnedBlockID: String?
    ) -> (text: String, sources: [CitationSource]) {
        let top = Array(results.prefix(3))
        if top.isEmpty {
            return (
                "\(reason)\n\nNo matching excerpts were found in this paper for that question.",
                []
            )
        }

        let built = PromptBuilder(maxContextCharacters: 3_600, maxExcerpts: 3, maxHistoryExchanges: 0)
            .build(
                paperTitle: paper.title,
                question: "",
                results: top,
                pinnedBlockID: pinnedBlockID
            )

        var lines: [String] = [
            "\(reason) Showing the top matching excerpts from the paper:",
            "",
        ]
        for source in built.citations {
            let section = source.sectionLabel
            let pagePart = source.pageIndex.map { " (p. \($0 + 1))" } ?? ""
            let snippet = Self.compactSnippet(source.excerpt, maxLength: 240)
            lines.append("[\(source.index)] \(section)\(pagePart): \(snippet)")
        }
        return (lines.joined(separator: "\n"), built.citations)
    }

    private func updateAssistantMessage(
        id: UUID,
        text: String,
        sources: [CitationSource],
        isExtractiveFallback: Bool,
        unavailableReason: String?,
        isStreaming: Bool
    ) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[idx].text = text
        messages[idx].sources = sources
        messages[idx].isExtractiveFallback = isExtractiveFallback
        messages[idx].unavailableReason = unavailableReason
        messages[idx].isStreaming = isStreaming
    }

    private func buildHistoryTurns(excludingLastCount: Int, limit: Int = 2) -> [QAHistoryTurn] {
        let validCount = max(0, messages.count - excludingLastCount)
        let prefix = messages.prefix(validCount)
        var turns: [QAHistoryTurn] = []
        var pendingQuestion: String?

        for msg in prefix {
            switch msg.role {
            case .user:
                pendingQuestion = msg.text
            case .assistant:
                if let q = pendingQuestion,
                   !msg.isExtractiveFallback,
                   !msg.offersOnDeviceRetry,
                   !msg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    turns.append(QAHistoryTurn(question: q, answer: msg.text))
                }
                pendingQuestion = nil
            }
        }
        return Array(turns.suffix(limit))
    }

    private static func isContextWindowOverflow(_ error: Error) -> Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            if let genError = error as? LanguageModelSession.GenerationError,
               case .exceededContextWindowSize = genError {
                return true
            }
        }
        // LanguageModelError ships with the iOS 27 SDK (Xcode 27, Swift 6.4); CI builds with Xcode 26.
        #if compiler(>=6.4)
        if #available(iOS 27.0, macOS 27.0, *) {
            if let lmError = error as? LanguageModelError,
               case .contextSizeExceeded = lmError {
                return true
            }
        }
        #endif
        #endif
        let desc = String(describing: error).lowercased()
        return desc.contains("context") && (desc.contains("exceed") || desc.contains("window") || desc.contains("size"))
    }

    private static func compactSnippet(_ text: String, maxLength: Int) -> String {
        let single = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard single.count > maxLength else { return single }
        let prefix = single.prefix(maxLength - 1)
        if let space = prefix.lastIndex(of: " "), single.distance(from: single.startIndex, to: space) > maxLength / 2 {
            return String(prefix[..<space]) + "…"
        }
        return String(prefix) + "…"
    }

    static func blockDisplayLabel(_ block: Block) -> String {
        switch block.kind {
        case .paragraph:
            return "Paragraph"
        case .table(let table):
            return table.label ?? "Table"
        case .figure(let figure):
            return figure.label ?? "Figure"
        case .equation(let eq):
            if let num = eq.number, !num.isEmpty {
                return "Equation \(num)"
            }
            return "Equation"
        case .heading(_, let number, let text):
            return [number, text].compactMap { $0 }.joined(separator: " ")
        case .list:
            return "List"
        case .code:
            return "Code"
        case .reference(let label, _):
            return label ?? "Reference"
        }
    }

    // MARK: - Persistence (Documents/Papers/<uuid>/qa.json)

    private func loadHistory() {
        guard let data = try? Data(contentsOf: qaFileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([QAMessage].self, from: data) else { return }
        messages = decoded.filter { !($0.role == .assistant && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
    }

    private func persistHistory() {
        let toSave = messages.filter { !($0.role == .assistant && $0.isStreaming && $0.text.isEmpty) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(toSave) else { return }
        try? FileManager.default.createDirectory(at: paperDirectory, withIntermediateDirectories: true)
        try? data.write(to: qaFileURL, options: .atomic)
    }

    // MARK: - Read Aloud (Separate Player Preserving Paper Playback Position)

    func toggleSpeak(
        message: QAMessage,
        engineManager: SpeechEngineManager,
        playback: PlaybackController
    ) {
        if speakingMessageID == message.id {
            stopSpeaking(resumePaperIfNeeded: true)
            return
        }

        let alreadyPausedPaper = wasPaperPlayingBeforeSpeech
        stopSpeaking(resumePaperIfNeeded: false)
        speechError = nil

        if playback.isPlaying {
            wasPaperPlayingBeforeSpeech = true
            pausedPlaybackController = playback
            playback.pause()
        } else {
            wasPaperPlayingBeforeSpeech = alreadyPausedPaper
            if alreadyPausedPaper && pausedPlaybackController == nil {
                pausedPlaybackController = playback
            }
        }

        let cleaned = CitationParser.stripCitationsForSpeech(message.text, sourceCount: message.sources.map(\.index).max() ?? 0)
        let normalized = TextNormalizer.normalize(cleaned)
        let sentences = Self.splitIntoSpeakableSegments(normalized)
        guard !sentences.isEmpty else {
            resumePausedPaperIfNeeded()
            return
        }

        let generation = UUID()
        speechGeneration = generation
        speakingMessageID = message.id
        isSynthesizingSpeech = true

        speechTask = Task { [weak self] in
            guard let self else { return }
            let resolved = await engineManager.resolvePlaybackEngine()
            guard !Task.isCancelled, self.speechGeneration == generation else { return }

            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio, options: [])
                try session.setActive(true)
            } catch {
                self.speechError = "Audio error: \(error.localizedDescription)"
                self.finishSpeaking(generation: generation, resumePaper: true)
                return
            }

            let speed = engineManager.playbackSpeed
            for (idx, segment) in sentences.enumerated() {
                guard !Task.isCancelled, self.speechGeneration == generation else { return }
                do {
                    let audio = try await resolved.engine.synthesize(segment, voiceID: resolved.voiceID, speed: 1.0)
                    guard !Task.isCancelled, self.speechGeneration == generation else { return }
                    self.isSynthesizingSpeech = false

                    let sampleRate = audio.sampleRate > 0 ? audio.sampleRate : 24_000
                    let trimmed = AudioTrim.trimSilence(audio.samples, sampleRate: sampleRate)
                    guard !trimmed.isEmpty else { continue }

                    let pauseAfter = idx == sentences.count - 1 ? 0.05 : 0.22
                    try await self.playSamples(trimmed, sampleRate: sampleRate, speed: speed, pauseAfter: pauseAfter, generation: generation)
                } catch is CancellationError {
                    return
                } catch {
                    guard self.speechGeneration == generation else { return }
                    self.speechError = "Speech failed: \(error.localizedDescription)"
                    self.finishSpeaking(generation: generation, resumePaper: true)
                    return
                }
            }

            self.finishSpeaking(generation: generation, resumePaper: true)
        }
    }

    func stopSpeaking(resumePaperIfNeeded: Bool = true) {
        speechGeneration = UUID()
        speechTask?.cancel()
        speechTask = nil
        answerPlayerNode.stop()
        speakingMessageID = nil
        isSynthesizingSpeech = false
        if resumePaperIfNeeded {
            resumePausedPaperIfNeeded()
        }
    }

    private func finishSpeaking(generation: UUID, resumePaper: Bool) {
        guard speechGeneration == generation else { return }
        speakingMessageID = nil
        isSynthesizingSpeech = false
        speechTask = nil
        if resumePaper {
            resumePausedPaperIfNeeded()
        }
    }

    private func resumePausedPaperIfNeeded() {
        guard wasPaperPlayingBeforeSpeech else { return }
        wasPaperPlayingBeforeSpeech = false
        let controller = pausedPlaybackController
        pausedPlaybackController = nil
        controller?.play()
    }

    private func playSamples(
        _ samples: [Float],
        sampleRate: Double,
        speed: Double,
        pauseAfter: Double,
        generation: UUID
    ) async throws {
        try configureAudioGraphIfNeeded(sampleRate: sampleRate, speed: speed)

        let silenceFrames = max(0, Int(pauseAfter * sampleRate))
        let totalFrames = max(1, samples.count + silenceFrames)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: false
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)) else {
            return
        }

        buffer.frameLength = AVAudioFrameCount(totalFrames)
        if let dst = buffer.floatChannelData?[0] {
            if !samples.isEmpty {
                samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        dst.update(from: base, count: samples.count)
                    }
                }
            }
            let remaining = totalFrames - samples.count
            if remaining > 0 {
                dst.advanced(by: samples.count).initialize(repeating: 0, count: remaining)
            }
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            guard speechGeneration == generation else {
                continuation.resume()
                return
            }
            answerPlayerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
                continuation.resume()
            }
            if !answerPlayerNode.isPlaying {
                answerPlayerNode.play()
            }
        }
    }

    private func configureAudioGraphIfNeeded(sampleRate: Double, speed: Double) throws {
        if !isAudioGraphAttached {
            answerAudioEngine.attach(answerPlayerNode)
            answerAudioEngine.attach(answerTimePitch)
            isAudioGraphAttached = true
        }
        if configuredSampleRate != sampleRate {
            if answerAudioEngine.isRunning {
                answerAudioEngine.pause()
            }
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: false
            ) else {
                throw NSError(domain: "PaperVoice.QA.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid audio format."])
            }
            answerAudioEngine.disconnectNodeInput(answerTimePitch)
            answerAudioEngine.connect(answerPlayerNode, to: answerTimePitch, format: format)
            answerAudioEngine.connect(answerTimePitch, to: answerAudioEngine.mainMixerNode, format: format)
            configuredSampleRate = sampleRate
        }
        answerTimePitch.rate = Float(min(max(speed, 0.75), 2.5))
        answerTimePitch.pitch = 0
        if !answerAudioEngine.isRunning {
            try answerAudioEngine.start()
        }
    }

    private static func splitIntoSpeakableSegments(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var segments: [String] = []
        var current = ""
        let sentences = trimmed.components(separatedBy: "\n")
        for line in sentences {
            let cleanLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanLine.isEmpty else { continue }

            // Split on sentence boundaries while keeping chunks <= 240 chars.
            let parts = cleanLine.replacingOccurrences(
                of: #"([.!?])\s+"#,
                with: "$1\n",
                options: .regularExpression
            ).components(separatedBy: "\n")

            for part in parts {
                let p = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !p.isEmpty else { continue }
                if current.isEmpty {
                    current = p
                } else if current.count + 1 + p.count <= 240 {
                    current += " " + p
                } else {
                    segments.append(current)
                    current = p
                }
            }
            if !current.isEmpty {
                segments.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }
}
