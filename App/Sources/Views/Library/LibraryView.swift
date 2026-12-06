import PaperModel
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var engineManager: SpeechEngineManager
    @Bindable var playback: PlaybackController
    @Bindable var syncService: SyncService

    @Binding var navigationPath: [PaperNavigationTarget]

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @AppStorage("libraryLayoutMode") private var layoutModeRaw: String = LibraryLayoutMode.grid.rawValue

    @State private var coverService = CoverService()
    @State private var searchQuery = ""
    @State private var sortOrder: LibrarySortOrder = .recentlyOpened
    @State private var selectedCollectionID: UUID?

    @State private var showingFileImporter = false
    @State private var showingSettings = false
    @State private var showingNewCollectionAlert = false
    @State private var newCollectionName = ""
    @State private var detailTargetPaper: Paper?
    @State private var collectionTargetPaper: Paper?
    @State private var renameTargetCollection: PaperCollection?
    @State private var renameCollectionText = ""
    @State private var importPickerError: String?

    private var layoutMode: LibraryLayoutMode {
        LibraryLayoutMode(rawValue: layoutModeRaw) ?? .grid
    }

    private var displayedPapers: [Paper] {
        libraryStore.filteredPapers(
            query: searchQuery,
            collectionID: selectedCollectionID,
            sortOrder: sortOrder
        )
    }

    private var continueItems: [ContinueShelfItem] {
        guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedCollectionID == nil else {
            return []
        }

        let inProgress: [ContinueShelfItem] = libraryStore.papers.compactMap { paper in
            guard let progress = libraryStore.progress(for: paper.id) else { return nil }
            // Finished papers leave the Continue shelf, as in Apple Books.
            guard libraryStore.progressFraction(for: paper) < 0.98 else { return nil }
            let lastOpened = max(progress.updatedAt, libraryStore.lastOpenedDate(for: paper))
            return ContinueShelfItem(
                id: paper.id,
                paper: paper,
                progressFraction: libraryStore.progressFraction(for: paper),
                lastOpened: lastOpened
            )
        }
        .sorted { $0.lastOpened > $1.lastOpened }

        if !inProgress.isEmpty {
            return Array(inProgress.prefix(8))
        }

        if let fallback = libraryStore.continueListeningPaper,
           libraryStore.progressFraction(for: fallback) < 0.98 {
            return [
                ContinueShelfItem(
                    id: fallback.id,
                    paper: fallback,
                    progressFraction: libraryStore.progressFraction(for: fallback),
                    lastOpened: libraryStore.lastOpenedDate(for: fallback)
                )
            ]
        }

        return []
    }

    private var showMiniPlayer: Bool {
        playback.paper != nil && !playback.utterances.isEmpty
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if layoutMode == .grid {
                    gridBody
                } else {
                    listBody
                }
            }
            .refreshable {
                await syncService.syncIfConfigured(libraryStore: libraryStore)
            }

            if showMiniPlayer {
                MiniPlayerBar(playback: playback)
            }
        }
        .navigationTitle("Library")
        .searchable(text: $searchQuery, prompt: "Search title, author, or text")
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Menu {
                    Picker("Sort", selection: $sortOrder) {
                        ForEach(LibrarySortOrder.allCases) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        layoutModeRaw = (layoutMode == .grid ? LibraryLayoutMode.list : .grid).rawValue
                    }
                } label: {
                    Label(
                        layoutMode == .grid ? "List View" : "Grid View",
                        systemImage: layoutMode == .grid ? LibraryLayoutMode.list.systemImage : LibraryLayoutMode.grid.systemImage
                    )
                }
                .accessibilityLabel(layoutMode == .grid ? "Switch to list view" : "Switch to grid view")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                if syncService.isSyncing {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    showingFileImporter = true
                } label: {
                    Label("Import", systemImage: "plus")
                }

                Button {
                    showingSettings = true
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.pdf, .papervoicePaper, .epubBook],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                libraryStore.enqueueImports(urls: urls)
            case .failure(let error):
                importPickerError = error.localizedDescription
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                SettingsView(
                    engineManager: engineManager,
                    playback: playback,
                    libraryStore: libraryStore,
                    syncService: syncService
                )
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showingSettings = false }
                    }
                }
            }
        }
        .sheet(item: $detailTargetPaper) { paper in
            PaperDetailSheet(
                paper: paper,
                libraryStore: libraryStore,
                coverService: coverService,
                playback: playback,
                onRead: {
                    openPaper(paper, autoPlay: false)
                },
                onListen: {
                    resumeOrOpenSpeech(for: paper)
                },
                onManageCollections: {
                    detailTargetPaper = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        collectionTargetPaper = paper
                    }
                },
                onDelete: {
                    deletePaper(paper)
                }
            )
        }
        .sheet(item: $collectionTargetPaper) { paper in
            PaperCollectionsSheet(paper: paper, libraryStore: libraryStore)
        }
        .alert("New Collection", isPresented: $showingNewCollectionAlert) {
            TextField("e.g. Security, Transformers", text: $newCollectionName)
            Button("Create") {
                libraryStore.createCollection(name: newCollectionName)
                newCollectionName = ""
            }
            Button("Cancel", role: .cancel) {
                newCollectionName = ""
            }
        }
        .alert("Rename Collection", isPresented: renameAlertBinding) {
            TextField("Collection name", text: $renameCollectionText)
            Button("Save") {
                if let col = renameTargetCollection {
                    libraryStore.renameCollection(col.id, to: renameCollectionText)
                }
                renameTargetCollection = nil
            }
            Button("Cancel", role: .cancel) {
                renameTargetCollection = nil
            }
        }
        .alert("Error", isPresented: errorAlertBinding) {
            Button("OK", role: .cancel) {
                libraryStore.lastError = nil
                importPickerError = nil
            }
        } message: {
            Text(libraryStore.lastError ?? importPickerError ?? "")
        }
    }

    // MARK: - Grid Layout

    private var gridColumns: [GridItem] {
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: 185, maximum: 235), spacing: 22, alignment: .top)]
        } else {
            return [GridItem(.adaptive(minimum: 148, maximum: 205), spacing: 16, alignment: .top)]
        }
    }

    private var horizontalSectionPadding: CGFloat {
        horizontalSizeClass == .regular ? 24 : 16
    }

    private var gridBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !libraryStore.importQueue.isEmpty {
                    ImportQueueSectionView(libraryStore: libraryStore)
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                        .padding(.horizontal, horizontalSectionPadding)
                }

                if !libraryStore.collections.isEmpty || !libraryStore.papers.isEmpty {
                    collectionChipsBar(horizontalPadding: horizontalSectionPadding)
                }

                if !continueItems.isEmpty {
                    ContinueShelfView(
                        items: continueItems,
                        coverService: coverService,
                        libraryStore: libraryStore,
                        activePlaybackPaperID: playback.paper?.id,
                        isPlaybackActive: playback.isPlaying,
                        livePlaybackFraction: playback.utterances.isEmpty ? nil : playback.progressFraction,
                        onOpen: { paper in
                            openPaper(paper, autoPlay: false)
                        },
                        onResume: { paper in
                            resumeOrOpenSpeech(for: paper)
                        },
                        contextMenu: { paper in
                            paperContextMenu(for: paper)
                        }
                    )
                }

                VStack(alignment: .leading, spacing: 14) {
                    if !displayedPapers.isEmpty {
                        HStack(alignment: .firstTextBaseline) {
                            Text(selectedCollectionName ?? "All Papers")
                                .font(.title3.weight(.bold))
                                .accessibilityAddTraits(.isHeader)

                            Text("\(displayedPapers.count)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)

                            Spacer()
                        }
                        .padding(.horizontal, horizontalSectionPadding)
                    }

                    if displayedPapers.isEmpty {
                        emptyStateView
                            .frame(maxWidth: .infinity)
                            .padding(.top, 36)
                            .padding(.horizontal, horizontalSectionPadding)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: horizontalSizeClass == .regular ? 24 : 20) {
                            ForEach(displayedPapers) { paper in
                                let entry = coverService.entry(for: paper.id)
                                let fraction = effectiveProgressFraction(for: paper)
                                let isPlaying = playback.paper?.id == paper.id && playback.isPlaying

                                Button {
                                    openPaper(paper, autoPlay: false)
                                } label: {
                                    PaperGridCardView(
                                        paper: paper,
                                        entry: entry,
                                        progressFraction: fraction,
                                        isPlaying: isPlaying
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    paperContextMenu(for: paper)
                                } preview: {
                                    PaperContextPreview(
                                        paper: paper,
                                        entry: entry,
                                        progressFraction: fraction
                                    )
                                }
                                .task(id: coverTaskID(for: paper)) {
                                    await coverService.ensureLoaded(
                                        for: paper,
                                        paperDirectory: libraryStore.paperDirectory(for: paper.id)
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, horizontalSectionPadding)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, showMiniPlayer ? 96 : 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - List Layout

    private var listBody: some View {
        List {
            if !libraryStore.importQueue.isEmpty {
                Section {
                    ImportQueueSectionView(libraryStore: libraryStore)
                }
            }

            if !libraryStore.collections.isEmpty || !libraryStore.papers.isEmpty {
                Section {
                    collectionChipsBar(horizontalPadding: 0)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            if !continueItems.isEmpty {
                Section {
                    ContinueShelfView(
                        items: continueItems,
                        coverService: coverService,
                        libraryStore: libraryStore,
                        activePlaybackPaperID: playback.paper?.id,
                        isPlaybackActive: playback.isPlaying,
                        livePlaybackFraction: playback.utterances.isEmpty ? nil : playback.progressFraction,
                        horizontalPadding: 0,
                        onOpen: { paper in
                            openPaper(paper, autoPlay: false)
                        },
                        onResume: { paper in
                            resumeOrOpenSpeech(for: paper)
                        },
                        contextMenu: { paper in
                            paperContextMenu(for: paper)
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if displayedPapers.isEmpty {
                Section {
                    emptyStateView
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                Section("\(selectedCollectionName ?? "All Papers") (\(displayedPapers.count))") {
                    ForEach(displayedPapers) { paper in
                        let entry = coverService.entry(for: paper.id)
                        let fraction = effectiveProgressFraction(for: paper)
                        let isPlaying = playback.paper?.id == paper.id && playback.isPlaying

                        Button {
                            openPaper(paper, autoPlay: false)
                        } label: {
                            PaperRowView(
                                paper: paper,
                                entry: entry,
                                progressFraction: fraction,
                                lastOpened: libraryStore.lastOpenedDate(for: paper),
                                collections: libraryStore.collections(for: paper.id),
                                isPlaying: isPlaying
                            )
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deletePaper(paper)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            paperContextMenu(for: paper)
                        } preview: {
                            PaperContextPreview(
                                paper: paper,
                                entry: entry,
                                progressFraction: fraction
                            )
                        }
                        .task(id: coverTaskID(for: paper)) {
                            await coverService.ensureLoaded(
                                for: paper,
                                paperDirectory: libraryStore.paperDirectory(for: paper.id)
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            if showMiniPlayer {
                Color.clear.frame(height: 82)
            }
        }
    }

    // MARK: - Helpers & Subviews

    private var selectedCollectionName: String? {
        guard let selectedCollectionID else { return nil }
        return libraryStore.collections.first(where: { $0.id == selectedCollectionID })?.name
    }

    private func coverTaskID(for paper: Paper) -> String {
        "\(paper.id.uuidString)-\(paper.blocks.count)-\(paper.coverImagePath ?? "")"
    }

    private func effectiveProgressFraction(for paper: Paper) -> Double {
        if playback.paper?.id == paper.id && !playback.utterances.isEmpty {
            return playback.progressFraction
        }
        return libraryStore.progressFraction(for: paper)
    }

    private func openPaper(_ paper: Paper, autoPlay: Bool) {
        navigationPath.append(PaperNavigationTarget(paperID: paper.id, autoPlay: autoPlay))
    }

    private func resumeOrOpenSpeech(for paper: Paper) {
        if playback.paper?.id == paper.id && !playback.utterances.isEmpty {
            playback.togglePlayPause()
        } else {
            openPaper(paper, autoPlay: true)
        }
    }

    private func collectionChipsBar(horizontalPadding: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                collectionChip(title: "All", isSelected: selectedCollectionID == nil) {
                    selectedCollectionID = nil
                }

                ForEach(libraryStore.collections) { col in
                    collectionChip(
                        title: "\(col.name) (\(col.paperIDs.count))",
                        isSelected: selectedCollectionID == col.id
                    ) {
                        selectedCollectionID = (selectedCollectionID == col.id) ? nil : col.id
                    }
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") {
                            renameTargetCollection = col
                            renameCollectionText = col.name
                        }
                        Button("Delete Collection", systemImage: "trash", role: .destructive) {
                            if selectedCollectionID == col.id {
                                selectedCollectionID = nil
                            }
                            libraryStore.deleteCollection(col.id)
                        }
                    }
                }

                Button {
                    showingNewCollectionAlert = true
                } label: {
                    Label("New Tag", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().strokeBorder(Color.secondary.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, horizontalPadding)
        }
    }

    private func collectionChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(isSelected ? Color.accentColor : Color(.secondarySystemFill))
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func paperContextMenu(for paper: Paper) -> some View {
        Button("Details…", systemImage: "info.circle") {
            detailTargetPaper = paper
        }

        Button("Collections…", systemImage: "tag") {
            collectionTargetPaper = paper
        }

        ShareLink(
            item: PaperPackageTransferable(
                paper: paper,
                paperDirectory: libraryStore.paperDirectory(for: paper.id)
            ),
            preview: SharePreview(paper.title, icon: Image(systemName: "doc.richtext"))
        ) {
            Label("Share .papervoice", systemImage: "square.and.arrow.up")
        }

        if FileManager.default.fileExists(atPath: libraryStore.originalPDFURL(for: paper.id).path) {
            let altSource: ImportSource = (paper.source == .arxivHTML) ? .pdfOnDevice : .arxivHTML
            let altLabel = (altSource == .arxivHTML)
                ? "Re-import via arXiv HTML"
                : "Re-import via On-Device PDF"
            Button(altLabel, systemImage: "arrow.triangle.2.circlepath") {
                Task { await libraryStore.reimport(paper: paper, using: altSource) }
            }
            .disabled(libraryStore.isImporting)
        }

        Divider()

        Button("Delete", systemImage: "trash", role: .destructive) {
            deletePaper(paper)
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label(
                libraryStore.papers.isEmpty ? "No Papers Yet" : "No Matching Papers",
                systemImage: "books.vertical"
            )
        } description: {
            if libraryStore.papers.isEmpty {
                Text("Import scientific PDFs, EPUBs, or .papervoice packages from Files, or share a document into PaperVoice.")
            } else {
                Text("Try clearing your search or collection filter.")
            }
        } actions: {
            if libraryStore.papers.isEmpty {
                Button("Import Documents") {
                    showingFileImporter = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func deletePaper(_ paper: Paper) {
        if playback.paper?.id == paper.id {
            playback.stop()
        }
        coverService.invalidate(paperID: paper.id)
        libraryStore.delete(paper: paper)
    }

    private var renameAlertBinding: Binding<Bool> {
        Binding(
            get: { renameTargetCollection != nil },
            set: { if !$0 { renameTargetCollection = nil } }
        )
    }

    private var errorAlertBinding: Binding<Bool> {
        Binding(
            get: { libraryStore.lastError != nil || importPickerError != nil },
            set: {
                if !$0 {
                    libraryStore.lastError = nil
                    importPickerError = nil
                }
            }
        )
    }
}

// MARK: - Navigation Target

struct PaperNavigationTarget: Hashable, Identifiable {
    var id: String { "\(paperID.uuidString)-\(autoPlay)" }
    let paperID: UUID
    let autoPlay: Bool
}

// MARK: - Grid Card & List Row

private struct PaperGridCardView: View {
    let paper: Paper
    let entry: CoverEntry
    let progressFraction: Double
    let isPlaying: Bool

    private var percentText: String {
        let pct = Int((progressFraction * 100).rounded())
        if pct >= 99 { return "Done" }
        if pct > 0 { return "\(pct)%" }
        return "New"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PaperCoverArtView(
                paper: paper,
                entry: entry,
                cornerRadius: 9,
                isPlaying: isPlaying,
                showShadow: true,
                fixedAspect: true
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(paper.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !paper.authors.isEmpty {
                    Text(paper.authors.prefix(2).joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                if progressFraction > 0 {
                    ProgressView(value: progressFraction)
                        .tint(entry.dominantColor?.color ?? .accentColor)
                }

                HStack(spacing: 6) {
                    SourceBadgeView(source: paper.source, compact: true)

                    Spacer(minLength: 4)

                    Text(percentText)
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityHint("Double tap to read, press and hold for options")
    }

    private var accessibilityDescription: String {
        var parts = [paper.title]
        if !paper.authors.isEmpty {
            parts.append("by \(paper.authors.prefix(2).joined(separator: ", "))")
        }
        parts.append(paper.source.badgeLabel)
        let pct = Int((progressFraction * 100).rounded())
        if pct > 0 {
            parts.append("\(pct) percent read")
        }
        return parts.joined(separator: ", ")
    }
}

private struct PaperRowView: View {
    let paper: Paper
    let entry: CoverEntry
    let progressFraction: Double
    let lastOpened: Date
    let collections: [PaperCollection]
    let isPlaying: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PaperCoverArtView(
                paper: paper,
                entry: entry,
                cornerRadius: 6,
                isPlaying: isPlaying,
                showShadow: true,
                fixedAspect: true
            )
            .frame(width: 54, height: 73)

            VStack(alignment: .leading, spacing: 5) {
                Text(paper.title)
                    .font(.headline)
                    .lineLimit(2)

                if !paper.authors.isEmpty {
                    Text(paper.authors.prefix(4).joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    SourceBadgeView(source: paper.source, compact: true)

                    if let arxivID = paper.arxivID, !arxivID.isEmpty {
                        Text("arXiv:\(arxivID)")
                            .font(.caption2.monospaced())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.14)))
                    }

                    ForEach(collections.prefix(2)) { col in
                        Text(col.name)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    }

                    Spacer()

                    Text(lastOpened, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    ProgressView(value: progressFraction)
                        .tint(entry.dominantColor?.color ?? .accentColor)

                    if progressFraction > 0 {
                        Text("\(Int((progressFraction * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Import Queue & Collections Sheet

private struct ImportQueueSectionView: View {
    @Bindable var libraryStore: LibraryStore

    private var hasFailures: Bool {
        libraryStore.importQueue.contains { if case .failed = $0.status { true } else { false } }
    }

    var body: some View {
        content
            // Successful imports clear themselves a few seconds after the queue finishes; failures stay.
            .task(id: libraryStore.isImporting) {
                guard !libraryStore.isImporting, !hasFailures else { return }
                try? await Task.sleep(for: .seconds(5))
                if !libraryStore.isImporting, !hasFailures { libraryStore.clearFinishedQueueItems() }
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Imports")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !libraryStore.isImporting {
                    Button("Clear") {
                        libraryStore.clearFinishedQueueItems()
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            ForEach(libraryStore.importQueue) { item in
                HStack(spacing: 10) {
                    statusIcon(for: item.status)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle(for: item))
                            .font(.subheadline)
                            .lineLimit(1)

                        Text(statusSubtitle(for: item.status))
                            .font(.caption)
                            .foregroundStyle(isFailed(item.status) ? Color.red : Color.secondary)
                            .lineLimit(2)
                    }

                    Spacer()

                    if isFinished(item.status) {
                        Button {
                            libraryStore.dismissQueueItem(id: item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func displayTitle(for item: ImportQueueItem) -> String {
        if case .succeeded(_, let title) = item.status {
            return title
        }
        return item.fileName
    }

    @ViewBuilder
    private func statusIcon(for status: ImportItemStatus) -> some View {
        switch status {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .inProgress:
            ProgressView()
                .controlSize(.small)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    private func statusSubtitle(for status: ImportItemStatus) -> String {
        switch status {
        case .queued: "Queued"
        case .inProgress(let phase): phase.description
        case .succeeded: "Imported"
        case .failed(let message): message
        }
    }

    private func isFailed(_ status: ImportItemStatus) -> Bool {
        if case .failed = status { return true }
        return false
    }

    private func isFinished(_ status: ImportItemStatus) -> Bool {
        switch status {
        case .succeeded, .failed: true
        case .queued, .inProgress: false
        }
    }
}

struct PaperCollectionsSheet: View {
    let paper: Paper
    @Bindable var libraryStore: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Add Collection") {
                    HStack {
                        TextField("Collection name", text: $newName)
                        Button("Add") {
                            if let created = libraryStore.createCollection(name: newName) {
                                libraryStore.togglePaper(paper.id, inCollection: created.id)
                            }
                            newName = ""
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("Collections") {
                    if libraryStore.collections.isEmpty {
                        Text("No collections yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(libraryStore.collections) { col in
                            let isMember = col.paperIDs.contains(paper.id)
                            Button {
                                libraryStore.togglePaper(paper.id, inCollection: col.id)
                            } label: {
                                HStack {
                                    Text(col.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if isMember {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Collections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
