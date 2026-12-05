import PaperModel
import SwiftUI

private enum ReaderSegment: Identifiable {
    case block(Block)
    case references(id: String, blocks: [Block])

    var id: String {
        switch self {
        case .block(let block): block.id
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

    @State private var showingOutline = false
    @State private var showingAppearance = false
    @State private var showingSettings = false
    @State private var pdfSheetPage: PDFPageSelection?
    @State private var isAutoScrollPaused = false
    @State private var fallbackBannerDismissed = false
    @State private var didAutoStart = false

    private var theme: ReaderTheme {
        engineManager.readerPreferences.theme
    }

    private var fontSize: Double {
        engineManager.readerPreferences.fontSize
    }

    private var lineSpacing: Double {
        engineManager.readerPreferences.lineSpacing
    }

    private var paperDirectory: URL {
        libraryStore.paperDirectory(for: paper.id)
    }

    private var hasOriginalPDF: Bool {
        FileManager.default.fileExists(atPath: libraryStore.originalPDFURL(for: paper.id).path)
    }

    private var footnotesByID: [String: Footnote] {
        Dictionary(uniqueKeysWithValues: paper.footnotes.map { ($0.id, $0) })
    }

    private var outlineEntries: [OutlineEntry] {
        paper.blocks.compactMap { block in
            guard case .heading(let level, let number, let text) = block.kind else { return nil }
            return OutlineEntry(id: block.id, level: level, number: number, text: text, pageIndex: block.pageIndex)
        }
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

        for block in paper.blocks {
            if case .reference = block.kind {
                refBuffer.append(block)
            } else {
                flushRefs()
                result.append(.block(block))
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

                        Divider()
                            .opacity(0.4)

                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(segments) { segment in
                                switch segment {
                                case .block(let block):
                                    BlockView(
                                        block: block,
                                        paperDirectory: paperDirectory,
                                        activeUtterance: activeUtteranceForReader,
                                        theme: theme,
                                        fontSize: fontSize,
                                        lineSpacing: lineSpacing,
                                        footnotesByID: footnotesByID,
                                        onTapPlay: { tapped in
                                            isAutoScrollPaused = false
                                            playback.playFromBlock(tapped.id)
                                        },
                                        onShowOriginalPage: { pageIdx in
                                            pdfSheetPage = PDFPageSelection(pageIndex: pageIdx)
                                        },
                                        onOpenCrossRef: { targetID in
                                            isAutoScrollPaused = true
                                            withAnimation(.easeInOut(duration: 0.3)) {
                                                proxy.scrollTo(targetID, anchor: .center)
                                            }
                                        }
                                    )
                                    .id(block.id)

                                case .references(let groupID, let refBlocks):
                                    ReferencesView(
                                        blocks: refBlocks,
                                        activeUtterance: activeUtteranceForReader,
                                        theme: theme,
                                        fontSize: fontSize,
                                        lineSpacing: lineSpacing,
                                        footnotesByID: footnotesByID,
                                        onTapBlock: { tapped in
                                            isAutoScrollPaused = false
                                            playback.playFromBlock(tapped.id)
                                        },
                                        onShowOriginalPage: { pageIdx in
                                            pdfSheetPage = PDFPageSelection(pageIndex: pageIdx)
                                        },
                                        onOpenCrossRef: { targetID in
                                            isAutoScrollPaused = true
                                            withAnimation(.easeInOut(duration: 0.3)) {
                                                proxy.scrollTo(targetID, anchor: .center)
                                            }
                                        }
                                    )
                                    .id(groupID)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: 700, alignment: .leading)
                    .padding(.horizontal, 18)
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
                    guard !isAutoScrollPaused,
                          playback.paper?.id == paper.id,
                          let newBlockID else { return }
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(newBlockID, anchor: .center)
                    }
                }

                VStack(spacing: 8) {
                    if isAutoScrollPaused,
                       playback.paper?.id == paper.id,
                       let blockID = playback.currentBlockID {
                        Button {
                            isAutoScrollPaused = false
                            withAnimation(.easeInOut(duration: 0.3)) {
                                proxy.scrollTo(blockID, anchor: .center)
                            }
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
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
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
                        ReaderAppearancePopover(preferences: $engineManager.readerPreferences)
                            .presentationCompactAdaptation(.popover)
                    }

                    Menu {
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
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(entry.id, anchor: .top)
                    }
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
        }
        .preferredColorScheme(theme.preferredColorScheme)
        .task(id: paper.id) {
            libraryStore.markOpened(paperID: paper.id)
            await playback.load(paper: paper, libraryStore: libraryStore, engineManager: engineManager)
            if autoStartPlayback && !didAutoStart {
                didAutoStart = true
                playback.play()
            }
        }
    }

    private var activeUtteranceForReader: Utterance? {
        guard playback.paper?.id == paper.id else { return nil }
        return playback.currentUtterance
    }

    private var currentBlockPageIndex: Int? {
        guard let blockID = playback.currentBlockID else { return nil }
        return paper.blocks.first(where: { $0.id == blockID })?.pageIndex
    }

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

                Text(paper.source == .arxivHTML ? "arXiv HTML" : "On-Device PDF")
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

            Text(paper.title)
                .font(.system(size: fontSize * 1.42, weight: .bold, design: .serif))
                .foregroundStyle(theme.textColor)
                .fixedSize(horizontal: false, vertical: true)

            if !paper.authors.isEmpty {
                Text(paper.authors.joined(separator: ", "))
                    .font(.system(size: max(14, fontSize * 0.88), design: .serif))
                    .foregroundStyle(theme.mutedTextColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
        }
        .padding()
        .frame(width: 280)
    }
}
