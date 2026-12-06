import Foundation
import SwiftUI

enum PaperVoiceReaderCommand: String, Sendable {
    case togglePlayPause
    case previousSentence
    case nextSentence
    case previousSection
    case nextSection
    case increaseTextSize
    case decreaseTextSize
    case dismissSheet
}

extension Notification.Name {
    static let paperVoiceReaderCommand = Notification.Name("local.papervoice.readerCommand")
}

struct WindowCommandActions {
    var openImporter: () -> Void
    var focusSearch: (() -> Void)?
    var setLayoutMode: ((LibraryLayoutMode) -> Void)?
    var currentLayoutMode: LibraryLayoutMode?
    var hasActiveSheet: Bool = false
    var dismissActiveSheet: (() -> Bool)?
    var openSelectedInNewWindow: (() -> Void)?
}

struct ReaderCommandActions {
    var togglePlayPause: (() -> Void)?
    var previousSentence: (() -> Void)?
    var nextSentence: (() -> Void)?
    var previousSection: (() -> Void)?
    var nextSection: (() -> Void)?
    var toggleFindInPaper: (() -> Void)?
    var highlightCurrentSentence: (() -> Void)?
    var dismissSheet: (() -> Bool)?
}

private struct WindowCommandActionsKey: FocusedValueKey {
    typealias Value = WindowCommandActions
}

private struct ReaderCommandActionsKey: FocusedValueKey {
    typealias Value = ReaderCommandActions
}

extension FocusedValues {
    var windowCommandActions: WindowCommandActions? {
        get { self[WindowCommandActionsKey.self] }
        set { self[WindowCommandActionsKey.self] = newValue }
    }

    var readerCommandActions: ReaderCommandActions? {
        get { self[ReaderCommandActionsKey.self] }
        set { self[ReaderCommandActionsKey.self] = newValue }
    }
}

struct PaperVoiceCommands: Commands {
    var engineManager: SpeechEngineManager
    var playback: PlaybackController

    @FocusedValue(\.windowCommandActions) private var windowActions
    @FocusedValue(\.readerCommandActions) private var readerActions

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Import Documents…", systemImage: "square.and.arrow.down") {
                windowActions?.openImporter()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(windowActions == nil)

            Button(readerActions?.toggleFindInPaper != nil ? "Find in Paper" : "Search Library", systemImage: "magnifyingglass") {
                if let toggleFind = readerActions?.toggleFindInPaper {
                    toggleFind()
                } else {
                    windowActions?.focusSearch?()
                }
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(readerActions?.toggleFindInPaper == nil && windowActions?.focusSearch == nil)

            if let openInWindow = windowActions?.openSelectedInNewWindow {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    openInWindow()
                }
            }
        }

        CommandMenu("View") {
            Button("Grid View", systemImage: "square.grid.2x2") {
                windowActions?.setLayoutMode?(.grid)
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(windowActions?.setLayoutMode == nil)

            Button("List View", systemImage: "list.bullet") {
                windowActions?.setLayoutMode?(.list)
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(windowActions?.setLayoutMode == nil)

            Divider()

            Button("Increase Text Size", systemImage: "textformat.size.larger") {
                adjustTextSize(delta: 1)
                postReaderCommand(.increaseTextSize)
            }
            .keyboardShortcut("+", modifiers: .command)

            Button("Decrease Text Size", systemImage: "textformat.size.smaller") {
                adjustTextSize(delta: -1)
                postReaderCommand(.decreaseTextSize)
            }
            .keyboardShortcut("-", modifiers: .command)

            if windowActions?.hasActiveSheet == true || readerActions?.dismissSheet != nil {
                Divider()
                Button("Close Sheet", systemImage: "xmark") {
                    let handledByWindow = windowActions?.dismissActiveSheet?() ?? false
                    let handledByReader = readerActions?.dismissSheet?() ?? false
                    if !handledByWindow && !handledByReader {
                        postReaderCommand(.dismissSheet)
                    }
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
        }

        CommandMenu("Playback") {
            Button(
                playback.isPlaying ? "Pause" : "Play",
                systemImage: playback.isPlaying ? "pause.fill" : "play.fill"
            ) {
                if let custom = readerActions?.togglePlayPause {
                    custom()
                } else {
                    playback.togglePlayPause()
                }
                postReaderCommand(.togglePlayPause)
            }
            .keyboardShortcut(.space, modifiers: [])
            .disabled(playback.utterances.isEmpty || playback.isBuildingScript)

            Divider()

            Button("Previous Sentence", systemImage: "backward.fill") {
                if let custom = readerActions?.previousSentence {
                    custom()
                } else {
                    playback.previousSentence()
                }
                postReaderCommand(.previousSentence)
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(playback.utterances.isEmpty)

            Button("Next Sentence", systemImage: "forward.fill") {
                if let custom = readerActions?.nextSentence {
                    custom()
                } else {
                    playback.nextSentence()
                }
                postReaderCommand(.nextSentence)
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(playback.utterances.isEmpty)

            Divider()

            Button("Previous Section", systemImage: "backward.end.fill") {
                if let custom = readerActions?.previousSection {
                    custom()
                } else {
                    playback.previousSection()
                }
                postReaderCommand(.previousSection)
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(playback.utterances.isEmpty)

            Button("Next Section", systemImage: "forward.end.fill") {
                if let custom = readerActions?.nextSection {
                    custom()
                } else {
                    playback.nextSection()
                }
                postReaderCommand(.nextSection)
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(playback.utterances.isEmpty)

            Divider()

            Button("Highlight Current Sentence", systemImage: "highlighter") {
                readerActions?.highlightCurrentSentence?()
            }
            .keyboardShortcut("h", modifiers: .command)
            .disabled(readerActions?.highlightCurrentSentence == nil || playback.currentUtterance == nil)
        }
    }

    @MainActor
    private func adjustTextSize(delta: Double) {
        let current = engineManager.readerPreferences.fontSize
        let updated = min(max(current + delta, 14), 28)
        engineManager.readerPreferences.fontSize = updated
    }

    @MainActor
    private func postReaderCommand(_ command: PaperVoiceReaderCommand) {
        NotificationCenter.default.post(name: .paperVoiceReaderCommand, object: command)
    }
}
