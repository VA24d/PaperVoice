import PaperModel
import SwiftUI

/// Detail pane shown beside the Highlights & Notes list until a highlight is opened.
struct HighlightsNotesDetailView: View {
    @Bindable var playback: PlaybackController
    var papers: [Paper]
    @Bindable var annotationStore: AnnotationStore
    var onBrowseLibrary: () -> Void

    private var showMiniPlayer: Bool {
        playback.paper != nil && !playback.utterances.isEmpty
    }

    private var totalCount: Int { annotationStore.allAnnotations(for: papers).count }

    var body: some View {
        ZStack(alignment: .bottom) {
            ContentUnavailableView {
                Label("Highlights & Notes", systemImage: "highlighter")
            } description: {
                Text(totalCount == 0
                     ? "Tap a sentence in a paper, then pick a colour to highlight it. Highlights, notes and Apple Pencil ink appear here."
                     : "\(totalCount) highlights and notes across your library. Select one to open it in context.")
            } actions: {
                Button("Browse Library", action: onBrowseLibrary)
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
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
