import SwiftUI

struct HighlightsNotesContentPlaceholderView: View {
    var body: some View {
        ContentUnavailableView(
            "No Highlights Yet",
            systemImage: "highlighter",
            description: Text("Highlighted passages and notes across your library will be listed here.")
        )
        .navigationTitle("Highlights & Notes")
    }
}

struct HighlightsNotesPlaceholderView: View {
    @Bindable var playback: PlaybackController
    var onBrowseLibrary: () -> Void

    private var showMiniPlayer: Bool {
        playback.paper != nil && !playback.utterances.isEmpty
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ContentUnavailableView {
                Label("Highlights & Notes", systemImage: "highlighter")
            } description: {
                Text("Text highlights, bookmarks, and Apple Pencil notes across your papers and books will appear here.")
            } actions: {
                Button("Browse Library", action: onBrowseLibrary)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))

            if showMiniPlayer {
                MiniPlayerBar(playback: playback)
            }
        }
        .navigationTitle("Highlights & Notes")
        .navigationBarTitleDisplayMode(.inline)
    }
}
