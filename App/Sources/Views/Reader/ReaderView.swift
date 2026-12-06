import PaperModel
import SwiftUI
import UIKit

private enum ReaderSegment: Identifiable {
    case block(Block)
    case sectionSummary(id: String, headingBlock: Block, sectionBlocks: [Block])
    case references(id: String, blocks: [Block])

    var id: String {
        switch self {
        case .block(let block): block.id
        case .sectionSummary(let id, _, _): id
        case .references(let id, _): id
        }
    }
}

struct ReaderView: View {
    let paper: Paper
    var autoStartPlayback: Bool = false

    @Bindable var libraryStore: LibraryStore
    @Bindable var engineManager: SpeechEngineManager
    @Bindable var playback: PlaybackController

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var hierarchy: ReaderLayout.Hierarchy
    @State private var collapsedHeadingIDs: Set<String>
    @State private var summaryService: SectionSummaryService?
    @State private var qaService: PaperQAService?

    @State private var showingOutline = false
    @State private var showingAsk = false
    @State private var askSeededBlock: Block?
    @State private var flashedBlockID: String?
    @State private var flashTask: Task<Void, Never>?
    @State private var pendingJumpBlockID: String?
    @State private var showingAppearance = false
    @State private var showingSettings = false
    @State private var pdfSheetPage: PDFPageSelection?
    @State private var isAutoScrollPaused = false
    @State private var fallbackBannerDismissed = false
    @State private var didAutoStart = false

    init(
        paper: Paper,
        autoStartPlayback: Bool = false,
        libraryStore: LibraryStore,
        engineManager: SpeechEngineManager,
        playback: PlaybackController
    ) {
        self.paper = paper
        self.autoStartPlayback = autoStartPlayback
        self.libraryStore = libraryStore
        self.engineManager = engineManager
        self.playback = playback

        let initialHierarchy = ReaderLayout.analyze(paper: paper)
        self._hierarchy = State(initialValue: initialHierarchy)
        self._collapsedHeadingIDs = State(
            initialValue: Self.loadCollapsedHeadingIDs(for: paper.id, hierarchy: initialHierarchy)
        )
    }

    private var theme: ReaderTheme {
        engineManager.readerPreferences.theme
    }

    private var effectiveFontSize: Double {
        let base = engineManager.readerPreferences.fontSize
        return horizontalSizeClass == .regular ? base + 2.0 : base
    }

    private var lineSpacing: Double {
        engineManager.readerPreferences.lineSpacing
    }

    private var horizontalPadding: CGFloat {
        horizontalSizeClass == .regular ? 24 : 18
    }

    private var paperDirectory: URL {
        libraryStore.paperDirectory(for: paper.id)
    }

    private var hasOriginalPDF: Bool {
        paper.source != .epub && FileManager.default.fileExists(atPath: libraryStore.originalPDFURL(for: paper.id).path)
    }

    private var sourceLabel: String {
        switch paper.source {
        case .arxivHTML: "arXiv HTML"
        case .pdfOnDevice: "On-Device PDF"
        case .epub: "EPUB"
        }
    }

    private var footnotesByID: [String: Footnote] {
        Dictionary(uniqueKeysWithValues: paper.footnotes.map { ($0.id, $0) })
    }

    private var outlineEntries: [OutlineEntry] {
        hierarchy.displayBlocks.compactMap { block in
            guard case .heading(let level, let number, let text) = block.kind else { return nil }
            return OutlineEntry(id: block.id, level: level, number: number, text: text, pageIndex: block.pageIndex)
        }
    }

    private var collapsibleHeadingSet: Set<String> {
        Set(hierarchy.collapsibleHeadingIDs)
    }

    private var canCollapseAnySection: Bool {
        !hierarchy.collapsibleHeadingIDs.isEmpty &&
        collapsedHeadingIDs.count < hierarchy.collapsibleHeadingIDs.count
    }

    private var canExpandAnySection: Bool {
        !collapsedHeadingIDs.isEmpty
    }

    private var activeFocusBlockID: String? {
        guard engineManager.readerPreferences.focusMode,
              playback.isPlaying,
              playback.paper?.id == paper.id else {
            return nil
        }
        return playback.currentBlockID
    }

    private var shouldShowPaperSummaryCard: Bool {
        guard engineManager.readerPreferences.showSummaries,
              let service = summaryService else {
            return false
        }
        return service.canShowPaperSummary(for: paper)
    }

    private var segments: [ReaderSegment] {
        var result: [ReaderSegment] = []
        var refBuffer: [Block] = []

        func flushRefs() {
            guard !refBuffer.isEmpty else { return }
            let groupID = "refs-\(refBuffer[0].id)"
            result.append(.references(id: groupID, blocks: refBuffer))
            refBuffer.removeAll()
        }

        for block in hierarchy.displayBlocks {
            let parents = hierarchy.parentHeadingIDsByBlockID[block.id] ?? []
            if parents.contains(where: { collapsedHeadingIDs.contains($0) }) {
                continue
            }

            if case .reference = block.kind, parents.isEmpty {
                refBuffer.append(block)
                continue
            }

            flushRefs()
            result.append(.block(block))

            if case .heading(let level, _, _) = block.kind,
               level <= 1,
               !collapsedHeadingIDs.contains(block.id),
               engineManager.readerPreferences.showSummaries,
               let service = summaryService,
               let sectionBlocks = hierarchy.blocksByLevel1HeadingID[block.id],
               service.canShowSectionSummary(headingBlock: block, sectionBlocks: sectionBlocks) {
                result.append(.sectionSummary(
                    id: "summary-\(block.id)",
                    headingBlock: block,
                    sectionBlocks: sectionBlocks
                ))
            }
        }
        flushRefs()
        return result
    }

    private var shouldShowFallbackBanner: Bool {
        guard !fallbackBannerDismissed else { return false }
        if engineManager.selectedEngineChoice == .kokoro {
            if case .ready = engineManager.kokoroState {
                return false
            }
            return true
        }
        return playback.isUsingFallbackEngine
    }

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    theme.backgroundColor
                        .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if shouldShowFallbackBanner {
                            fallbackBanner
                        }

                        if let error = playback.playbackError {
                            errorBanner(error)
                        }

                        paperHeader
                            .opacity(activeFocusBlockID == nil ? 1.0 : 0.35)

                        Divider()
                            .opacity(activeFocusBlockID == nil ? 0.4 : 0.18)

                        if shouldShowPaperSummaryCard, let service = summaryService {
                            SummaryCardView(
                                title: "Paper in short",
                                summary: service.summary(for: SectionSummaryService.paperSummaryKey),
                                isLoading: service.isLoading(key: SectionSummaryService.paperSummaryKey),
                                theme: theme,
                                fontSize: effectiveFontSize,
                                lineSpacing: lineSpacing,
                                isPaperOverview: true
                            )
                            .opacity(activeFocusBlockID == nil ? 1.0 : 0.35)
                            .onAppear {
                                service.ensurePaperSummary(for: paper)
                            }
                        }

                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(segments) { segment in
                                segmentView(segment, proxy: proxy)
                            }
                        }
                        .animation(.easeInOut(duration: 0.25), value: activeFocusBlockID)
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 120)
                    .frame(maxWidth: .infinity)
                }
                .onScrollPhaseChange { _, newPhase in
                    if newPhase == .interacting && playback.isPlaying {
                        isAutoScrollPaused = true
                    }
                }
                .onChange(of: playback.currentBlockID) { _, newBlockID in
                    guard playback.paper?.id == paper.id, let newBlockID else { return }
                    let didExpand = expandSectionsContaining(blockID: newBlockID, includeSelfIfHeading: true)
                    guard !isAutoScrollPaused else { return }
                    scrollToBlock(newBlockID, anchor: .center, proxy: proxy, didExpand: didExpand)
                }

                VStack(spacing: 8) {
                    if isAutoScrollPaused,
                       playback.paper?.id == paper.id,
                       let blockID = playback.currentBlockID {
                        Button {
                            isAutoScrollPaused = false
                            let didExpand = expandSectionsContaining(blockID: blockID, includeSelfIfHeading: true)
                            scrollToBlock(blockID, anchor: .center, proxy: proxy, didExpand: didExpand)
                        } label: {
                            Label("Jump to Current", systemImage: "arrow.down.to.line")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    MiniPlayerBar(playback: playback)
                }
                }

                if showingAsk && horizontalSizeClass == .regular {
                    Divider()
                    askPanelContent(proxy: proxy, isSidePanel: true)
                        .frame(width: 380)
                        .background(Color(.systemBackground))
                        .transition(.move(edge: .trailing))
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        askSeededBlock = nil
                        if horizontalSizeClass == .regular {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                showingAsk.toggle()
                            }
                        } else {
                            showingAsk = true
                        }
                    } label: {
                        Image(systemName: "sparkles")
                    }
                    .accessibilityLabel("Ask about this paper")

                    Button {
                        showingOutline = true
                    } label: {
                        Image(systemName: "list.bullet.indent")
                    }
                    .accessibilityLabel("Outline")

                    if hasOriginalPDF {
                        Button {
                            let page = currentBlockPageIndex ?? 0
                            pdfSheetPage = PDFPageSelection(pageIndex: page)
                        } label: {
                            Image(systemName: "doc.text.magnifyingglass")
                        }
                        .accessibilityLabel("Show Original PDF")
                    }

                    Button {
                        showingAppearance = true
                    } label: {
                        Image(systemName: "textformat.size")
                    }
                    .accessibilityLabel("Reading Appearance")
                    .popover(isPresented: $showingAppearance) {
                        ReaderAppearancePopover(
                            preferences: $engineManager.readerPreferences,
                            isSummaryModelAvailable: SectionSummaryService.isModelAvailable
                        )
                        .presentationCompactAdaptation(.popover)
                    }

                    Menu {
                        if canCollapseAnySection {
                            Button("Collapse All Sections", systemImage: "rectangle.compress.vertical") {
                                collapseAllSections()
                            }
                        }
                        if canExpandAnySection {
                            Button("Expand All Sections", systemImage: "rectangle.expand.vertical") {
                                expandAllSections()
                            }
                        }

                        if !hierarchy.collapsibleHeadingIDs.isEmpty {
                            Divider()
                        }

                        ShareLink(
                            item: PaperPackageTransferable(paper: paper, paperDirectory: paperDirectory),
                            preview: SharePreview(paper.title, icon: Image(systemName: "doc.richtext"))
                        ) {
                            Label("Share .papervoice", systemImage: "square.and.arrow.up")
                        }

                        if hasOriginalPDF {
                            let altSource: ImportSource = (paper.source == .arxivHTML) ? .pdfOnDevice : .arxivHTML
                            let altLabel = (altSource == .arxivHTML)
                                ? "Re-import via arXiv HTML"
                                : "Re-import via On-Device PDF"
                            Button(altLabel, systemImage: "arrow.triangle.2.circlepath") {
                                Task {
                                    await libraryStore.reimport(paper: paper, using: altSource)
                                    if let updated = libraryStore.papers.first(where: { $0.id == paper.id }) {
                                        let refreshed = ReaderLayout.analyze(paper: updated)
                                        hierarchy = refreshed
                                        collapsedHeadingIDs = Self.loadCollapsedHeadingIDs(for: updated.id, hierarchy: refreshed)
                                        await playback.load(
                                            paper: updated,
                                            libraryStore: libraryStore,
                                            engineManager: engineManager
                                        )
                                    }
                                }
                            }
                            .disabled(libraryStore.isImporting)
                        }

                        Divider()

                        Button("Voice & Speech Settings", systemImage: "slider.horizontal.3") {
                            showingSettings = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More actions")
                }
            }
            .sheet(isPresented: $showingOutline) {
                OutlineSheet(
                    entries: outlineEntries,
                    currentBlockID: playback.currentBlockID
                ) { entry in
                    isAutoScrollPaused = true
                    let didExpand = expandSectionsContaining(blockID: entry.id, includeSelfIfHeading: true)
                    scrollToBlock(entry.id, anchor: .top, proxy: proxy, didExpand: didExpand)
                }
            }
            .sheet(item: $pdfSheetPage) { selection in
                PDFPageSheet(
                    pdfURL: libraryStore.originalPDFURL(for: paper.id),
                    initialPageIndex: selection.pageIndex
                )
            }
            .sheet(isPresented: $showingSettings) {
                NavigationStack {
                    SettingsView(
                        engineManager: engineManager,
                        playback: playback,
                        libraryStore: libraryStore,
                        syncService: nil
                    )
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showingSettings = false }
                        }
                    }
                }
            }
            .sheet(isPresented: askSheetBinding) {
                askPanelContent(proxy: proxy, isSidePanel: false)
                    .presentationDetents([.medium, .large])
            }
            .onChange(of: pendingJumpBlockID) { _, blockID in
                guard let blockID else { return }
                pendingJumpBlockID = nil
                jumpToCitedBlock(blockID, proxy: proxy)
            }
        }
        .preferredColorScheme(theme.preferredColorScheme)
        .onChange(of: paper) { _, newPaper in
            let updated = ReaderLayout.analyze(paper: newPaper)
            hierarchy = updated
            collapsedHeadingIDs = Self.loadCollapsedHeadingIDs(for: newPaper.id, hierarchy: updated)
            summaryService?.cancelAll()
            summaryService = SectionSummaryService(
                paperID: newPaper.id,
                paperDirectory: libraryStore.paperDirectory(for: newPaper.id)
            )
            qaService?.stopGenerating()
            qaService?.stopSpeaking(resumePaperIfNeeded: false)
            qaService = PaperQAService(
                paper: newPaper,
                paperDirectory: libraryStore.paperDirectory(for: newPaper.id)
            )
        }
        .onDisappear {
            summaryService?.cancelAll()
            qaService?.stopGenerating()
            qaService?.stopSpeaking(resumePaperIfNeeded: false)
            flashTask?.cancel()
        }
        .task(id: paper.id) {
            #if DEBUG
            ReaderLayout.verifySelfCheckOnce()
            #endif
            if summaryService?.paperID != paper.id {
                summaryService?.cancelAll()
                summaryService = SectionSummaryService(paperID: paper.id, paperDirectory: paperDirectory)
            }
            if qaService?.paper.id != paper.id {
                qaService?.stopGenerating()
                qaService?.stopSpeaking(resumePaperIfNeeded: false)
                qaService = PaperQAService(paper: paper, paperDirectory: paperDirectory)
            }
            libraryStore.markOpened(paperID: paper.id)
            await playback.load(paper: paper, libraryStore: libraryStore, engineManager: engineManager)
            if playback.paper?.id == paper.id, let activeID = playback.currentBlockID {
                _ = expandSectionsContaining(blockID: activeID, includeSelfIfHeading: true)
            }
            if autoStartPlayback && !didAutoStart {
                didAutoStart = true
                playback.play()
            }
            #if DEBUG && targetEnvironment(simulator)
            await runSimulatorQAHooksIfRequested()
            #endif
        }
    }

    @ViewBuilder
    private func segmentView(_ segment: ReaderSegment, proxy: ScrollViewProxy) -> some View {
        switch segment {
        case .block(let block):
            let isCollapsible = collapsibleHeadingSet.contains(block.id)
            let isDimmed = activeFocusBlockID != nil && activeFocusBlockID != block.id

            BlockView(
                block: block,
                paperDirectory: paperDirectory,
                activeUtterance: activeUtteranceForReader,
                theme: theme,
                fontSize: effectiveFontSize,
                lineSpacing: lineSpacing,
                footnotesByID: footnotesByID,
                isCollapsibleHeading: isCollapsible,
                isCollapsed: collapsedHeadingIDs.contains(block.id),
                isFlashed: flashedBlockID == block.id,
                onToggleCollapse: isCollapsible ? { toggleSection(block.id) } : nil,
                onTapPlay: { tapped in
                    isAutoScrollPaused = false
                    playback.playFromBlock(tapped.id)
                },
                onShowOriginalPage: { pageIdx in
                    if hasOriginalPDF {
                        pdfSheetPage = PDFPageSelection(pageIndex: pageIdx)
                    }
                },
                onOpenCrossRef: { targetID in
                    isAutoScrollPaused = true
                    let didExpand = expandSectionsContaining(blockID: targetID, includeSelfIfHeading: true)
                    scrollToBlock(targetID, anchor: .center, proxy: proxy, didExpand: didExpand)
                },
                onAskAboutBlock: { selected in
                    askSeededBlock = selected
                    showingAsk = true
                }
            )
            .opacity(isDimmed ? 0.35 : 1.0)
            .id(block.id)

        case .sectionSummary(let id, let headingBlock, let sectionBlocks):
            if let service = summaryService {
                SummaryCardView(
                    title: "In short",
                    summary: service.summary(for: headingBlock.id),
                    isLoading: service.isLoading(key: headingBlock.id),
                    theme: theme,
                    fontSize: effectiveFontSize,
                    lineSpacing: lineSpacing
                )
                .opacity(activeFocusBlockID == nil ? 1.0 : 0.35)
                .onAppear {
                    service.ensureSectionSummary(headingBlock: headingBlock, sectionBlocks: sectionBlocks)
                }
                .id(id)
            }

        case .references(let groupID, let refBlocks):
            let containsActive = activeFocusBlockID.map { id in
                refBlocks.contains(where: { $0.id == id })
            } ?? false
            let isDimmed = activeFocusBlockID != nil && !containsActive

            ReferencesView(
                blocks: refBlocks,
                activeUtterance: activeUtteranceForReader,
                theme: theme,
                fontSize: effectiveFontSize,
                lineSpacing: lineSpacing,
                footnotesByID: footnotesByID,
                onTapBlock: { tapped in
                    isAutoScrollPaused = false
                    playback.playFromBlock(tapped.id)
                },
                onShowOriginalPage: { pageIdx in
                    if hasOriginalPDF {
                        pdfSheetPage = PDFPageSelection(pageIndex: pageIdx)
                    }
                },
                onOpenCrossRef: { targetID in
                    isAutoScrollPaused = true
                    let didExpand = expandSectionsContaining(blockID: targetID, includeSelfIfHeading: true)
                    scrollToBlock(targetID, anchor: .center, proxy: proxy, didExpand: didExpand)
                }
            )
            .opacity(isDimmed ? 0.35 : 1.0)
            .id(groupID)
        }
    }

    private var askSheetBinding: Binding<Bool> {
        Binding(
            get: { showingAsk && horizontalSizeClass != .regular },
            set: { if !$0 { showingAsk = false } }
        )
    }

    @ViewBuilder
    private func askPanelContent(proxy: ScrollViewProxy, isSidePanel: Bool) -> some View {
        let activeService = qaService ?? PaperQAService(paper: paper, paperDirectory: paperDirectory)
        AskView(
            qaService: activeService,
            engineManager: engineManager,
            playback: playback,
            seededBlock: $askSeededBlock,
            isSidePanel: isSidePanel,
            onJumpToBlock: { targetBlockID in
                jumpToCitedBlock(targetBlockID, proxy: proxy)
            },
            onCloseSidePanel: {
                withAnimation(.easeInOut(duration: 0.22)) {
                    showingAsk = false
                }
            }
        )
        .onAppear {
            if qaService == nil {
                qaService = activeService
            }
        }
    }

    private func jumpToCitedBlock(_ blockID: String, proxy: ScrollViewProxy) {
        isAutoScrollPaused = true
        let didExpand = expandSectionsContaining(blockID: blockID, includeSelfIfHeading: true)
        scrollToBlock(blockID, anchor: .center, proxy: proxy, didExpand: didExpand)
        flashTask?.cancel()
        flashedBlockID = blockID
        flashTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            flashedBlockID = nil
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runSimulatorQAHooksIfRequested() async {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "openAsk") {
            showingAsk = true
        }
        guard let rawQuestions = defaults.string(forKey: "askQuestions"),
              let service = qaService else {
            return
        }
        if defaults.bool(forKey: "clearQA") {
            service.clearConversation()
        }
        showingAsk = true
        let questions = rawQuestions
            .components(separatedBy: "||")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for q in questions {
            service.ask(question: q)
            while service.isGenerating {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if defaults.bool(forKey: "jumpFirstCitation"),
           let target = service.messages.last(where: { $0.role == .assistant && !$0.sources.isEmpty })?.sources.first {
            if horizontalSizeClass != .regular {
                showingAsk = false
                try? await Task.sleep(for: .milliseconds(350))
            }
            pendingJumpBlockID = target.primaryBlockID
        }
    }
    #endif

    private var activeUtteranceForReader: Utterance? {
        guard playback.paper?.id == paper.id else { return nil }
        return playback.currentUtterance
    }

    private var currentBlockPageIndex: Int? {
        guard let blockID = playback.currentBlockID else { return nil }
        return paper.blocks.first(where: { $0.id == blockID })?.pageIndex
    }

    // MARK: - Section Collapse State

    private static func collapsedStorageKey(for paperID: UUID) -> String {
        "papervoice.collapsedSections.\(paperID.uuidString)"
    }

    private static func loadCollapsedHeadingIDs(
        for paperID: UUID,
        hierarchy: ReaderLayout.Hierarchy
    ) -> Set<String> {
        let key = collapsedStorageKey(for: paperID)
        if let stored = UserDefaults.standard.array(forKey: key) as? [String] {
            return Set(stored).intersection(Set(hierarchy.collapsibleHeadingIDs))
        }
        return hierarchy.defaultCollapsedHeadingIDs
    }

    private func persistCollapsedSections() {
        let key = Self.collapsedStorageKey(for: paper.id)
        UserDefaults.standard.set(Array(collapsedHeadingIDs).sorted(), forKey: key)
    }

    private func toggleSection(_ headingID: String) {
        withAnimation(.easeInOut(duration: 0.22)) {
            if collapsedHeadingIDs.contains(headingID) {
                collapsedHeadingIDs.remove(headingID)
            } else {
                collapsedHeadingIDs.insert(headingID)
            }
        }
        persistCollapsedSections()
    }

    private func collapseAllSections() {
        withAnimation(.easeInOut(duration: 0.22)) {
            collapsedHeadingIDs = Set(hierarchy.collapsibleHeadingIDs)
        }
        persistCollapsedSections()
    }

    private func expandAllSections() {
        withAnimation(.easeInOut(duration: 0.22)) {
            collapsedHeadingIDs.removeAll()
        }
        persistCollapsedSections()
    }

    @discardableResult
    private func expandSectionsContaining(blockID: String, includeSelfIfHeading: Bool) -> Bool {
        var toExpand = hierarchy.parentHeadingIDsByBlockID[blockID] ?? []
        if includeSelfIfHeading && collapsibleHeadingSet.contains(blockID) {
            toExpand.append(blockID)
        }
        let needed = toExpand.filter { collapsedHeadingIDs.contains($0) }
        guard !needed.isEmpty else { return false }

        withAnimation(.easeInOut(duration: 0.22)) {
            for id in needed {
                collapsedHeadingIDs.remove(id)
            }
        }
        persistCollapsedSections()
        return true
    }

    private func scrollToBlock(
        _ targetID: String,
        anchor: UnitPoint,
        proxy: ScrollViewProxy,
        didExpand: Bool
    ) {
        if didExpand {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(60))
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(targetID, anchor: anchor)
                }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.3)) {
                proxy.scrollTo(targetID, anchor: anchor)
            }
        }
    }

    // MARK: - Subviews

    private var paperHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let arxivID = paper.arxivID, !arxivID.isEmpty {
                    Text("arXiv:\(arxivID)")
                        .font(.caption.monospaced().weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(theme.secondaryBackgroundColor))
                        .foregroundStyle(theme.mutedTextColor)
                }

                Text(sourceLabel)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(theme.secondaryBackgroundColor))
                    .foregroundStyle(theme.mutedTextColor)

                Spacer()

                if hasOriginalPDF {
                    Button {
                        pdfSheetPage = PDFPageSelection(pageIndex: currentBlockPageIndex ?? 0)
                    } label: {
                        Label("PDF", systemImage: "doc.richtext")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            nonHyphenatedTitleText(paper.title)
                .font(.system(size: effectiveFontSize * 1.38, weight: .bold, design: .serif))
                .foregroundStyle(theme.textColor)
                .fixedSize(horizontal: false, vertical: true)

            if !paper.authors.isEmpty {
                Text(paper.authors.joined(separator: ", "))
                    .font(.system(size: max(14, effectiveFontSize * 0.86), design: .serif))
                    .foregroundStyle(theme.mutedTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func nonHyphenatedTitleText(_ string: String) -> Text {
        var attr = AttributedString(string)
        let style = NSMutableParagraphStyle()
        style.hyphenationFactor = 0
        attr.uiKit.paragraphStyle = style
        return Text(attr)
    }

    private var fallbackBanner: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "waveform.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 4) {
                switch engineManager.kokoroState {
                case .notInstalled:
                    Text("Using Apple voice fallback")
                        .font(.subheadline.weight(.semibold))
                    Text("Download Kokoro neural voice for natural offline reading.")
                        .font(.caption)
                        .foregroundStyle(theme.mutedTextColor)
                case .downloading(let progress):
                    Text("Downloading Kokoro neural voice… \(Int(progress * 100))%")
                        .font(.subheadline.weight(.semibold))
                    ProgressView(value: progress)
                case .unavailable(let reason):
                    Text("Using Apple voice")
                        .font(.subheadline.weight(.semibold))
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(theme.mutedTextColor)
                case .ready:
                    EmptyView()
                }

                if let err = engineManager.downloadError {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            if case .notInstalled = engineManager.kokoroState {
                Button("Download") {
                    Task { await engineManager.downloadKokoroModel() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button {
                fallbackBannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.mutedTextColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss voice banner")
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(theme.secondaryBackgroundColor)
        )
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(theme.textColor)
            Spacer()
            Button("Dismiss") {
                playback.playbackError = nil
            }
            .font(.caption.weight(.semibold))
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.red.opacity(0.12))
        )
    }
}

private struct PDFPageSelection: Identifiable {
    let id = UUID()
    let pageIndex: Int
}

private struct ReaderAppearancePopover: View {
    @Binding var preferences: ReaderPreferences
    let isSummaryModelAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Appearance")
                .font(.headline)

            Picker("Theme", selection: $preferences.theme) {
                ForEach(ReaderTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Font Size")
                    Spacer()
                    Text("\(Int(preferences.fontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)

                Slider(value: $preferences.fontSize, in: 14 ... 28, step: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line Spacing")
                    Spacer()
                    Text("\(Int(preferences.lineSpacing)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)

                Slider(value: $preferences.lineSpacing, in: 2 ... 14, step: 1)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Toggle("Focus Mode", isOn: $preferences.focusMode)
                    .font(.subheadline)

                Text("Dim other blocks while playing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, -6)

                Toggle("Show Summaries", isOn: $preferences.showSummaries)
                    .font(.subheadline)
                    .disabled(!isSummaryModelAvailable)

                if !isSummaryModelAvailable {
                    Text("Requires Apple Intelligence on supported devices")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, -6)
                }
            }
        }
        .padding()
        .frame(width: 280)
    }
}
