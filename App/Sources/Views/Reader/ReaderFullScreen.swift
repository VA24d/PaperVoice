import Observation

/// Shared flag for the reader's full-screen mode. The reader sets it; the window shell watches it
/// to collapse the iPad sidebar and content columns. Never persisted.
@MainActor
@Observable
final class ReaderFullScreen {
    static let shared = ReaderFullScreen()
    var isActive = false
    private init() {}
}
