import PaperModel
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Bindable var engineManager: SpeechEngineManager
    @Bindable var playback: PlaybackController
    @Bindable var libraryStore: LibraryStore
    var syncService: SyncService?

    @State private var showingFolderPicker = false
    @State private var folderPickerError: String?

    var body: some View {
        Form {
            voiceEngineSection
            speechRulesSection
            syncSection
            readerAppearanceSection
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first, let syncService else { return }
                do {
                    try syncService.setSyncFolder(url)
                    folderPickerError = nil
                    Task {
                        await syncService.sync(libraryStore: libraryStore)
                    }
                } catch {
                    folderPickerError = "Could not access folder: \(error.localizedDescription)"
                }
            case .failure(let error):
                folderPickerError = error.localizedDescription
            }
        }
        .onChange(of: engineManager.speechSettings) { _, _ in
            Task {
                await playback.rebuildScriptForSettingsChange()
            }
        }
        .onChange(of: engineManager.playbackSpeed) { _, newSpeed in
            if abs(playback.speed - newSpeed) > 0.005 {
                playback.speed = newSpeed
            }
        }
        .task {
            await engineManager.refreshStates()
        }
    }

    // MARK: - Sections

    private var voiceEngineSection: some View {
        Section {
            Picker("Engine", selection: $engineManager.selectedEngineChoice) {
                ForEach(VoiceEngineChoice.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }

            if engineManager.selectedEngineChoice == .kokoro {
                kokoroStatusRow
            }

            if !engineManager.availableVoices.isEmpty {
                Picker("Voice", selection: $engineManager.selectedVoiceID) {
                    ForEach(engineManager.availableVoices) { voice in
                        Text("\(voice.name) (\(voice.quality))")
                            .tag(voice.id)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Speed")
                    Spacer()
                    Text(String(format: "%.2gx", engineManager.playbackSpeed))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $engineManager.playbackSpeed, in: 0.75 ... 2.5, step: 0.05)
            }
        } header: {
            Text("Voice & Playback")
        } footer: {
            Text("Kokoro runs on-device after its model is downloaded. Apple System voices are always available as a fallback.")
        }
    }

    @ViewBuilder
    private var kokoroStatusRow: some View {
        switch engineManager.kokoroState {
        case .ready:
            HStack {
                Label("Kokoro Model Ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
            }
        case .notInstalled:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Kokoro Model Not Downloaded", systemImage: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Download") {
                        Task { await engineManager.downloadKokoroModel() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                if let err = engineManager.downloadError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Downloading Kokoro Model…")
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                ProgressView(value: progress)
            }
        case .unavailable(let reason):
            Label("Kokoro Unavailable: \(reason)", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var speechRulesSection: some View {
        Group {
            Section {
                Picker("Formulas", selection: $engineManager.speechSettings.formulaMode) {
                    Text("Explain").tag(FormulaReadingMode.explain)
                    Text("Read symbols").tag(FormulaReadingMode.literal)
                }

                if !engineManager.isAppleIntelligenceAvailable {
                    Label("Explanations need Apple Intelligence; reading symbols instead.", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Formulas")
            } footer: {
                Text("Explain describes formulas in plain words; Read symbols speaks each symbol.")
            }

            Section {
                Picker("Tables", selection: $engineManager.speechSettings.tableMode) {
                    Text("Summary").tag(TableReadingMode.summary)
                    Text("Caption only").tag(TableReadingMode.captionOnly)
                    Text("Every row").tag(TableReadingMode.rowByRow)
                }
            } header: {
                Text("Tables")
            } footer: {
                Text("Summary states the main finding; otherwise reads the caption or every row.")
            }

            Section {
                Toggle("Skip Citations", isOn: $engineManager.speechSettings.skipCitations)
                Toggle("Say Abbreviations as Words", isOn: $engineManager.speechSettings.expandAbbreviations)
                Toggle("Read Figure Captions", isOn: $engineManager.speechSettings.readFigureCaptions)
                Toggle("Read Footnotes", isOn: $engineManager.speechSettings.readFootnotes)
                Toggle("Read Code Blocks", isOn: $engineManager.speechSettings.readCode)
                Toggle("Read Acknowledgements", isOn: $engineManager.speechSettings.readAcknowledgements)
                Toggle("Read References", isOn: $engineManager.speechSettings.readReferences)
                Toggle("Read Appendix", isOn: $engineManager.speechSettings.readAppendix)
            } header: {
                Text("Speech Content")
            } footer: {
                Text("Changes rebuild the reading script for the active paper while preserving your current section.")
            }
        }
    }

    @ViewBuilder
    private var syncSection: some View {
        if let syncService {
            Section {
                if let folderName = syncService.syncFolderName, syncService.isConfigured {
                    LabeledContent("Sync Folder") {
                        Text(folderName)
                            .foregroundStyle(.secondary)
                    }

                    if let lastSynced = syncService.lastSyncedAt {
                        LabeledContent("Last Synced") {
                            Text(lastSynced, style: .relative)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        Task { await syncService.sync(libraryStore: libraryStore) }
                    } label: {
                        HStack {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if syncService.isSyncing {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(syncService.isSyncing)

                    Button("Change Sync Folder…") {
                        showingFolderPicker = true
                    }

                    Button("Disconnect Sync Folder", role: .destructive) {
                        syncService.clearSyncFolder()
                    }
                } else {
                    Button {
                        showingFolderPicker = true
                    } label: {
                        Label("Choose Sync Folder…", systemImage: "folder.badge.plus")
                    }
                }

                if let error = folderPickerError ?? syncService.lastSyncError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("iPhone & iPad Sync (via Files)")
            } footer: {
                Text("Pick any folder in iCloud Drive or On My Device. Papers, collections, and reading progress sync without paid iCloud entitlements.")
            }
        }
    }

    private var readerAppearanceSection: some View {
        Section("Reader Typography") {
            Picker("Theme", selection: $engineManager.readerPreferences.theme) {
                ForEach(ReaderTheme.allCases) { theme in
                    Text(theme.displayName).tag(theme)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Font Size")
                    Spacer()
                    Text("\(Int(engineManager.readerPreferences.fontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $engineManager.readerPreferences.fontSize, in: 14 ... 28, step: 1)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line Spacing")
                    Spacer()
                    Text("\(Int(engineManager.readerPreferences.lineSpacing)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $engineManager.readerPreferences.lineSpacing, in: 2 ... 14, step: 1)
            }
        }
    }
}
