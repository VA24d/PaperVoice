import Annotations
import PaperModel
import SwiftUI

/// iPhone Search tab: titles, authors, full text and notes across the whole library.
struct LibrarySearchTabView: View {
    let libraryStore: LibraryStore
    let onSelectHit: (Paper, LibrarySearchHit) -> Void

    @State private var annotationStore = AnnotationStore.shared
    @State private var query = ""

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var papersByID: [UUID: Paper] {
        Dictionary(libraryStore.papers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        Group {
            if trimmedQuery.isEmpty {
                ContentUnavailableView(
                    "Search Your Library",
                    systemImage: "magnifyingglass",
                    description: Text("Titles, authors, the full text of every paper and book, and your notes.")
                )
            } else {
                LibrarySearchResultsView(
                    query: trimmedQuery,
                    hits: annotationStore.librarySearchHits,
                    isSearching: annotationStore.isSearchingLibrary,
                    papersByID: papersByID,
                    onSelectHit: onSelectHit
                )
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Title, author, or text")
        .task(id: libraryStore.papers.map(\.id)) {
            await annotationStore.syncLibrarySearchIndex(papers: libraryStore.papers)
        }
        .task(id: trimmedQuery) {
            guard !trimmedQuery.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            _ = await annotationStore.searchLibrary(query: trimmedQuery, papers: libraryStore.papers)
        }
    }
}
