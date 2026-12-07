import Observation

/// Shared flag for the reader's full-screen mode. The reader sets it; the window shell watches it
/// to collapse the iPad sidebar and content columns. Never persisted.
@MainActor
@Observable
final class ReaderFullScreen {
    static let shared = ReaderFullScreen()
    /// The Mac uses the system's window full screen (green button, View > Enter Full Screen, which
    /// also owns Control-Command-F), so the reader's own mode exists only on iPhone and iPad.
    #if targetEnvironment(macCatalyst)
    nonisolated static let isSupported = false
    #else
    nonisolated static let isSupported = true
    #endif
    var isActive = false
    private init() {}
}
