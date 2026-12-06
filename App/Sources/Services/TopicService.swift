import Foundation
import Observation
import OSLog
import PaperModel
import PDFKit

#if canImport(FoundationModels)
import FoundationModels
#endif

private let topicLog = Logger(subsystem: "local.papervoice.app", category: "topics")

#if canImport(FoundationModels)
@available(iOS 26.0, macOS 26.0, *)
@Generable
struct TopicPathGuess {
    @Guide(description: "Broad field, 1 to 3 words, Title Case. Several documents share a field. Copy an existing field when it fits. Never put the subtopic here.")
    var field: String

    @Guide(description: "Specific subtopic inside the field, 1 to 4 words, Title Case. Copy an existing subtopic of that field when it fits.")
    var subtopic: String
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
struct TopicGuess {
    var primary: TopicPathGuess

    @Guide(description: "Zero to two secondary paths. Empty unless the document clearly spans another area.", .maximumCount(2))
    var secondary: [TopicPathGuess]
}

@available(iOS 26.0, macOS 26.0, *)
@Generable
struct SubtopicGuess {
    @Guide(description: "One specific subtopic, Title Case, 1 to 4 words.")
    var subtopic: String
}
#endif

/// Files papers and books in a topic tree (field, subtopic, optionally deeper) without blocking the UI or playback.
///
/// Uses Apple's on-device model when available. Otherwise a keyword table fills in, marked `.autoBasic`
/// so a later run with Apple Intelligence upgrades it. Topics the user set are never touched.
@Observable
@MainActor
final class TopicService {
    private(set) var isWorking = false
    /// Items finished and total in the current run, for a progress label. Nil when idle.
    private(set) var progress: (done: Int, total: Int)?
    private(set) var usesAppleIntelligence = false
    /// Items moved one level deeper by the last "Re-sort topics" run.
    private(set) var lastSplitCount = 0

    @ObservationIgnored private weak var store: LibraryStore?
    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var queued: Set<UUID> = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var done = 0
    @ObservationIgnored private var total = 0
    /// Set during "Re-sort": the tree built by this run, so old automatic topics do not bias new ones.
    @ObservationIgnored private var runVocabulary: [[String]]?
    @ObservationIgnored private var splitAfterRun = false

    func attach(to store: LibraryStore) {
        self.store = store
    }

    // MARK: - Triggers

    /// Right after an import succeeds.
    func paperImported(_ paperID: UUID) {
        enqueue([paperID])
    }

    /// At launch: items with no topics, plus basic ones when the model can now upgrade them.
    func backfillMissing() {
        guard let store else { return }
        let aiAvailable = Self.modelAvailable
        let ids = store.papers.filter { paper in
            guard let topics = paper.topics else { return true }
            return aiAvailable && topics.source == .autoBasic
        }.map(\.id)
        enqueue(ids)
    }

    /// "Re-sort topics": re-runs the whole library from a clean tree, then splits nodes that grew past 8 items
    /// into subtopics. User edits are kept. Without Apple Intelligence it only fills gaps, so it never
    /// downgrades model results to keyword guesses.
    func resortAll() {
        guard let store, worker == nil else { return }
        let aiAvailable = Self.modelAvailable
        let ids = store.papers.filter { paper in
            switch paper.topics?.source {
            case .user: return false
            case .auto: return aiAvailable
            case .autoBasic, nil: return true
            }
        }.map(\.id)
        runVocabulary = store.papers.compactMap { $0.topics?.source == .user ? $0.topics : nil }.flatMap(\.paths)
        splitAfterRun = aiAvailable
        lastSplitCount = 0
        if ids.isEmpty {
            splitAfterRun = false
            runVocabulary = nil
            if aiAvailable { startSplitOnly() }
            return
        }
        enqueue(ids)
    }

    // MARK: - Queue

    private func enqueue(_ ids: [UUID]) {
        for id in ids where queued.insert(id).inserted {
            queue.append(id)
            total += 1
        }
        guard worker == nil, !queue.isEmpty else { return }
        isWorking = true
        progress = (done, total)
        worker = Task(priority: .utility) { [weak self] in
            await self?.drain()
        }
    }

    private func startSplitOnly() {
        guard worker == nil else { return }
        isWorking = true
        worker = Task(priority: .utility) { [weak self] in
            await self?.splitCrowdedNodes()
            self?.finish()
        }
    }

    private func drain() async {
        while let id = queue.first {
            queue.removeFirst()
            await process(id)
            queued.remove(id)
            done += 1
            progress = (done, total)
            // Let playback and UI work in between items.
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { break }
        }
        if splitAfterRun, !Task.isCancelled { await splitCrowdedNodes() }
        finish()
    }

    private func finish() {
        queue.removeAll()
        queued.removeAll()
        done = 0
        total = 0
        progress = nil
        isWorking = false
        runVocabulary = nil
        splitAfterRun = false
        worker = nil
    }

    private func vocabulary() -> [[String]] {
        runVocabulary ?? TopicIndex.existingPaths(in: store?.papers ?? [])
    }

    private func process(_ id: UUID) async {
        guard let store, let paper = store.papers.first(where: { $0.id == id }) else { return }
        if paper.topics?.source == .user { return }
        let aiAvailable = Self.modelAvailable
        usesAppleIntelligence = aiAvailable
        // A model result is not replaced by a keyword guess.
        if !aiAvailable, paper.topics?.source == .auto { return }

        let pdfURL = store.originalPDFURL(for: id)
        let category = paper.source == .epub ? nil : await Task.detached(priority: .utility) {
            Self.arxivStampCategory(pdfURL: pdfURL)
        }.value
        let input = TopicInput(paper: paper, arxivCategory: category)
        let existing = vocabulary()

        var result: TopicAssignment?
        if aiAvailable {
            result = await Self.classifyWithModel(input, existing: existing)
        }
        if result == nil { result = TopicHeuristic.classify(input, existing: existing) }
        guard var result else { return }
        // New branches stay two levels deep; going deeper is the split step of a re-sort.
        result = Self.limitingDepth(result, existing: existing)
        if store.applyAutoTopics(result, for: id), runVocabulary != nil {
            for path in result.paths { runVocabulary?.append(path) }
        }
    }

    // MARK: - Splitting crowded nodes

    /// Moves items filed directly on a node with more than 8 items one level down. Runs only from "Re-sort topics".
    private func splitCrowdedNodes() async {
        guard let store, Self.modelAvailable else { return }
        for node in TopicIndex.oversizedNodes(in: store.papers) {
            // Phase 1: propose a subtopic per item. Nothing is stored yet.
            var proposals: [(id: UUID, path: [String])] = []
            var subtopics: [[String]] = []
            for id in node.directIDs {
                if Task.isCancelled { return }
                guard let paper = store.papers.first(where: { $0.id == id }),
                      let topics = paper.topics, topics.source != .user else { continue }
                guard let sub = await Self.classifySubtopic(TopicInput(paper: paper), under: node.path, existing: subtopics) else { continue }
                let deeper = TopicNormalizer.reusePath(node.path + [sub], existing: subtopics)
                guard deeper.count == node.path.count + 1 else { continue }
                subtopics.append(deeper)
                proposals.append((id, deeper))
                try? await Task.sleep(for: .milliseconds(150))
            }
            // A split must group: keep it only when subtopics are shared (at most half as many as items).
            let distinct = Set(proposals.map { TopicNormalizer.pathKey($0.path) }).count
            guard distinct >= 2, distinct * 2 <= proposals.count else { continue }
            // Phase 2: apply.
            for proposal in proposals {
                guard let topics = store.papers.first(where: { $0.id == proposal.id })?.topics else { continue }
                let newPaths = topics.paths.map { TopicNormalizer.pathKey($0) == TopicNormalizer.pathKey(node.path) ? proposal.path : $0 }
                guard let updated = TopicAssignment.make(paths: newPaths, source: .auto, reusing: subtopics) else { continue }
                if store.applyAutoTopics(updated, for: proposal.id) { lastSplitCount += 1 }
            }
        }
    }

    // MARK: - Model

    static var modelAvailable: Bool { PaperQAService.checkModelAvailability().isAvailable }

    static func limitingDepth(_ assignment: TopicAssignment, existing: [[String]]) -> TopicAssignment {
        var out = assignment
        out.primary = TopicNormalizer.limitingNewDepth(out.primary, existing: existing)
        out.secondary = out.secondary.map { TopicNormalizer.limitingNewDepth($0, existing: existing) }
        return TopicAssignment.make(paths: out.paths, source: assignment.source, reusing: existing) ?? assignment
    }

    /// One model call, retried once with a shorter excerpt if the context fills. Nil on any failure.
    static func classifyWithModel(_ input: TopicInput, existing: [[String]]) async -> TopicAssignment? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            var attempt = input
            for limit in [TopicInput.excerptLimit, 600] {
                attempt.excerpt = String(input.excerpt.prefix(limit))
                do {
                    let session = LanguageModelSession(instructions: TopicPrompt.instructions)
                    let options = GenerationOptions(temperature: 0.1, maximumResponseTokens: 160)
                    let response = try await session.respond(
                        to: TopicPrompt.prompt(for: attempt, existing: existing),
                        generating: TopicGuess.self,
                        options: options
                    )
                    let guess = response.content
                    return TopicAssignment.make(
                        paths: ([guess.primary] + guess.secondary).map { [$0.field, $0.subtopic] },
                        source: .auto,
                        reusing: existing
                    )
                } catch is CancellationError {
                    return nil
                } catch {
                    topicLog.error("topic model failed: \(String(describing: error), privacy: .public)")
                    continue
                }
            }
        }
        #endif
        return nil
    }

    static func classifySubtopic(_ input: TopicInput, under node: [String], existing: [[String]]) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            var short = input
            short.excerpt = String(input.excerpt.prefix(900))
            let siblings = existing.compactMap { $0.last }
            var prompt = TopicPrompt.prompt(for: short, existing: [])
            if !siblings.isEmpty { prompt += "\nExisting subtopics: " + Array(Set(siblings)).sorted().joined(separator: ", ") }
            do {
                let session = LanguageModelSession(instructions: TopicPrompt.splitInstructions(node: node))
                let response = try await session.respond(
                    to: prompt, generating: SubtopicGuess.self,
                    options: GenerationOptions(temperature: 0.1, maximumResponseTokens: 40)
                )
                return TopicNormalizer.normalize(response.content.subtopic)
            } catch {
                return nil
            }
        }
        #endif
        return nil
    }

    // MARK: - arXiv stamp

    /// "[cs.CR]" from the arXiv margin stamp on the first page of the original PDF.
    nonisolated static func arxivStampCategory(pdfURL: URL) -> String? {
        guard let doc = PDFDocument(url: pdfURL), let text = doc.page(at: 0)?.string else { return nil }
        guard let range = text.range(of: #"arXiv:[^\s\[]+\s*\[[A-Za-z\-\.]+\]"#, options: .regularExpression) else { return nil }
        return TopicHeuristic.arxivCategory(id: nil, text: String(text[range]))
    }
}
