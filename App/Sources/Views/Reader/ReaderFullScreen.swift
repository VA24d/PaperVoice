import Observation
import SwiftUI

/// Shared flag for the reader's full-screen mode. The reader sets it; the window shell watches it
/// to collapse the iPad sidebar and content columns. Never persisted.
@MainActor
@Observable
final class ReaderFullScreen {
    static let shared = ReaderFullScreen()
    /// iPhone and iPad toggle their own full screen. On the Mac the focus mode follows the window's
    /// system full screen (green button, View > Enter Full Screen), so the buttons toggle that instead.
    nonisolated static let isSupported = true
    var isActive = false
    private init() {}
}

private struct MacWindowFullScreenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while this (main) window is in system full screen on the Mac. Always false elsewhere.
    var macWindowIsFullScreen: Bool {
        get { self[MacWindowFullScreenKey.self] }
        set { self[MacWindowFullScreenKey.self] = newValue }
    }
}
