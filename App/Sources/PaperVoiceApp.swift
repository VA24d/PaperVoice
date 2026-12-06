import PaperModel
import SwiftUI

@main
struct PaperVoiceApp: App {
    @State private var libraryStore = LibraryStore()
    @State private var engineManager = SpeechEngineManager()
    @State private var playbackController = PlaybackController()
    @State private var syncService = SyncService()
    @State private var navigationPath: [PaperNavigationTarget] = []

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $navigationPath) {
                LibraryView(
                    libraryStore: libraryStore,
                    engineManager: engineManager,
                    playback: playbackController,
                    syncService: syncService,
                    navigationPath: $navigationPath
                )
                .navigationDestination(for: PaperNavigationTarget.self) { target in
                    if let paper = libraryStore.papers.first(where: { $0.id == target.paperID }) {
                        ReaderView(
                            paper: paper,
                            autoStartPlayback: target.autoPlay,
                            libraryStore: libraryStore,
                            engineManager: engineManager,
                            playback: playbackController
                        )
                    } else {
                        ContentUnavailableView(
                            "Paper Unavailable",
                            systemImage: "doc.questionmark",
                            description: Text("This paper may have been deleted.")
                        )
                    }
                }
            }
            .task {
                libraryStore.onLibraryMutated = {
                    Task {
                        await syncService.syncIfConfigured(libraryStore: libraryStore)
                    }
                }
                await engineManager.refreshStates()
                await syncService.syncIfConfigured(libraryStore: libraryStore)
                libraryStore.importFromDropFolder()
                #if DEBUG && targetEnvironment(simulator)
                // Simulator testing: `simctl launch <dev> local.papervoice.app -importPaths a.pdf:b.pdf`
                if let raw = UserDefaults.standard.string(forKey: "importPaths") {
                    let urls = raw.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
                    libraryStore.enqueueImports(urls: urls)
                }
                // `-openPaper <title substring>` opens the reader; add `-autoPlay YES` to start speech.
                if let needle = UserDefaults.standard.string(forKey: "openPaper"),
                   let paper = libraryStore.papers.first(where: { $0.title.localizedCaseInsensitiveContains(needle) }) {
                    let autoPlay = UserDefaults.standard.bool(forKey: "autoPlay")
                    navigationPath = [PaperNavigationTarget(paperID: paper.id, autoPlay: autoPlay)]
                }
                #endif
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    libraryStore.importFromDropFolder()
                    Task {
                        await syncService.syncIfConfigured(libraryStore: libraryStore)
                    }
                }
            }
            .onOpenURL { url in
                libraryStore.enqueueImports(urls: [url])
            }
        }
    }
}
