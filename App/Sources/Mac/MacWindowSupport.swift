#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// Configures the hosting window scene the moment the view lands in a window: unified titlebar toolbar,
/// visible window title, and a minimum window size.
private final class MacWindowConfiguratorView: UIView {
    var minimumSize = CGSize(width: 900, height: 600)

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let scene = window?.windowScene else { return }
        scene.titlebar?.toolbarStyle = .unified
        scene.titlebar?.titleVisibility = .visible
        scene.sizeRestrictions?.minimumSize = minimumSize
    }
}

private struct MacWindowConfigurator: UIViewRepresentable {
    let minimumSize: CGSize

    func makeUIView(context: Context) -> UIView {
        let view = MacWindowConfiguratorView()
        view.minimumSize = minimumSize
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

extension View {
    /// Mac Catalyst window chrome (unified toolbar, title, minimum size). Apply once per window root.
    func macWindowChrome(minimumSize: CGSize = CGSize(width: 900, height: 600)) -> some View {
        background(MacWindowConfigurator(minimumSize: minimumSize))
    }
}

/// Root of the "Settings…" window (⌘,).
struct MacSettingsWindowView: View {
    var engineManager: SpeechEngineManager
    var playback: PlaybackController
    var libraryStore: LibraryStore
    var syncService: SyncService

    var body: some View {
        NavigationStack {
            SettingsView(
                engineManager: engineManager,
                playback: playback,
                libraryStore: libraryStore,
                syncService: syncService
            )
        }
        .frame(minWidth: 520, minHeight: 480)
        .macWindowChrome(minimumSize: CGSize(width: 520, height: 480))
    }
}
#endif
