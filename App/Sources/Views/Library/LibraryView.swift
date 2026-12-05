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

    @State private var searchQuery = ""
    @State private var sortOrder: LibrarySortOrder = .recentlyOpened
    @State private var selectedCollectionID: UUID?

    @State private var showingFileImporter = false
    @State private var showingSettings = false
    @State private var showingNewCollectionAlert = false
    @State private var newCollectionName = ""
    @State private var collectionTargetPaper: Paper?
    @State private var renameTargetCollection: PaperCollection?
    @State private var renameCollectionText = ""
    @State private var importPickerError: String?

    private var displayedPapers: [Paper] {
        libraryStore.filteredPapers(
            query: searchQuery,
            collectionID: selectedCollectionID,
            sortOrder: sortOrder
        )
    }

    private var continuePaper: Paper? {
        guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedCollectionID == nil else {
            return nil
        }
        return libraryStore.continueListeningPaper
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if horizontalSizeClass == .regular {
                    iPadGridBody
                } else {
                    iPhoneListBody
                }
            }
            .refreshable {
                await syncService.syncIfConfigured(libraryStore: libraryStore)
            }

            if playback.paper != nil && !playback.utterances.isEmpty {
                MiniPlayerBar(playback: playback)
            }
        }
        .navigationTitle("PaperVoice")
        .searchable(text: $searchQuery, prompt: "Search title, author, or text")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Sort", selection: $sortOrder) {
                        ForEach(LibrarySortOrder.allCases) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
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
            allowedContentTypes: [.pdf, .papervoicePaper],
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

    // MARK: - iPhone List Layout

    private var iPhoneListBody: some View {
        List {
            if !libraryStore.importQueue.isEmpty {
                Section {
                    ImportQueueSectionView(libraryStore: libraryStore)
                }
            }

            if !libraryStore.collections.isEmpty || !libraryStore.papers.isEmpty {
                Section {
                    collectionChipsBar
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            if let continuePaper {
                Section("Continue Listening") {
                    ContinueListeningRow(
                        paper: continuePaper,
                        progressFraction: libraryStore.progressFraction(for: continuePaper),
                        lastOpened: libraryStore.lastOpenedDate(for: continuePaper),
                        onOpen: {
                            navigationPath.append(PaperNavigationTarget(paperID: continuePaper.id, autoPlay: false))
                        },
                        onResume: {
                            navigationPath.append(PaperNavigationTarget(paperID: continuePaper.id, autoPlay: true))
                        }
                    )
                }
            }

            if displayedPapers.isEmpty {
                Section {
                    emptyStateView
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else {
                Section("Papers (\(displayedPapers.count))") {
                    ForEach(displayedPapers) { paper in
                        Button {
                            navigationPath.append(PaperNavigationTarget(paperID: paper.id, autoPlay: false))
                        } label: {
                            PaperRowView(
                                paper: paper,
                                progressFraction: libraryStore.progressFraction(for: paper),
                                lastOpened: libraryStore.lastOpenedDate(for: paper),
                                collections: libraryStore.collections(for: paper.id)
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
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            if playback.paper != nil && !playback.utterances.isEmpty {
                Color.clear.frame(height: 82)
            }
        }
    }

    // MARK: - iPad Grid Layout

    private var iPadGridBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !libraryStore.importQueue.isEmpty {
                    ImportQueueSectionView(libraryStore: libraryStore)
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                }

                collectionChipsBar

                if let continuePaper {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Continue Listening")
                            .font(.headline)
                            .foregroundStyle(.secondary)

                        ContinueListeningRow(
                            paper: continuePaper,
                            progressFraction: libraryStore.progressFraction(for: continuePaper),
                            lastOpened: libraryStore.lastOpenedDate(for: continuePaper),
                            onOpen: {
                                navigationPath.append(PaperNavigationTarget(paperID: continuePaper.id, autoPlay: false))
                            },
                            onResume: {
                                navigationPath.append(PaperNavigationTarget(paperID: continuePaper.id, autoPlay: true))
                            }
                        )
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 14)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                    }
                }

                if displayedPapers.isEmpty {
                    emptyStateView
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else {
                    let columns = [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 16)]
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(displayedPapers) { paper in
                            Button {
                                navigationPath.append(PaperNavigationTarget(paperID: paper.id, autoPlay: false))
                            } label: {
                                PaperCardView(
                                    paper: paper,
                                    progressFraction: libraryStore.progressFraction(for: paper),
                                    lastOpened: libraryStore.lastOpenedDate(for: paper),
                                    collections: libraryStore.collections(for: paper.id)
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                paperContextMenu(for: paper)
                            }
                        }
                    }
                }
            }
            .padding()
            .padding(.bottom, (playback.paper != nil && !playback.utterances.isEmpty) ? 90 : 20)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Subviews & Menus

    private var collectionChipsBar: some View {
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
            .padding(.horizontal, horizontalSizeClass == .regular ? 0 : 16)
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
                systemImage: "doc.richtext"
            )
        } description: {
            if libraryStore.papers.isEmpty {
                Text("Import one or more scientific PDFs from Files, or share a PDF into PaperVoice.")
            } else {
                Text("Try clearing your search or collection filter.")
            }
        } actions: {
            if libraryStore.papers.isEmpty {
                Button("Import PDFs") {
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

// MARK: - Supporting Rows & Cards

private struct ContinueListeningRow: View {
    let paper: Paper
    let progressFraction: Double
    let lastOpened: Date
    let onOpen: () -> Void
    let onResume: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(paper.title)
                    .font(.headline)
                    .lineLimit(2)

                if !paper.authors.isEmpty {
                    Text(paper.authors.prefix(3).joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                ProgressView(value: progressFraction)
                    .tint(.accentColor)

                HStack {
                    Text("\(Int((progressFraction * 100).rounded()))% read")
                    Text("•")
                    Text(lastOpened, style: .relative)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)

            Button(action: onResume) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 38))
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Resume listening")
        }
        .padding(.vertical, 4)
    }
}

private struct PaperRowView: View {
    let paper: Paper
    let progressFraction: Double
    let lastOpened: Date
    let collections: [PaperCollection]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                if let arxivID = paper.arxivID, !arxivID.isEmpty {
                    Text("arXiv:\(arxivID)")
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }

                Text(paper.source == .arxivHTML ? "arXiv" : "PDF")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                    .foregroundStyle(Color.accentColor)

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

            ProgressView(value: progressFraction)
                .tint(.accentColor)
        }
        .padding(.vertical, 4)
    }
}

private struct PaperCardView: View {
    let paper: Paper
    let progressFraction: Double
    let lastOpened: Date
    let collections: [PaperCollection]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let arxivID = paper.arxivID, !arxivID.isEmpty {
                    Text("arXiv:\(arxivID)")
                        .font(.caption2.monospaced())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }

                Text(paper.source == .arxivHTML ? "arXiv" : "PDF")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                    .foregroundStyle(Color.accentColor)

                Spacer()

                Text(lastOpened, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(paper.title)
                .font(.headline)
                .lineLimit(3)
                .multilineTextAlignment(.leading)

            if !paper.authors.isEmpty {
                Text(paper.authors.prefix(4).joined(separator: ", "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if !collections.isEmpty {
                HStack(spacing: 4) {
                    ForEach(collections.prefix(3)) { col in
                        Text(col.name)
                            .font(.caption2)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: progressFraction)
                    .tint(.accentColor)
                Text("\(Int((progressFraction * 100).rounded()))% read")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 165, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}

private struct ImportQueueSectionView: View {
    @Bindable var libraryStore: LibraryStore

    var body: some View {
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

private struct PaperCollectionsSheet: View {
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
