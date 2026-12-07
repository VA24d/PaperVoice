import Annotations
import PaperModel
import SwiftUI

/// Library-wide full-text + notes search results view grouped by paper.
struct LibrarySearchResultsView: View {
    let query: String
    let hits: [LibrarySearchHit]
    let isSearching: Bool
    let papersByID: [UUID: Paper]
    let onSelectHit: (Paper, LibrarySearchHit) -> Void

    private struct PaperGroup: Identifiable {
        let id: UUID
        let paper: Paper?
        let title: String
        let authors: [String]
        let hits: [LibrarySearchHit]
        let bestRank: Double
    }

    private var groupedPapers: [PaperGroup] {
        let grouped = Dictionary(grouping: hits, by: \.paperID)
        return grouped.map { paperID, paperHits in
            let sortedHits = paperHits.sorted { $0.rank < $1.rank }
            let paper = papersByID[paperID]
            let first = sortedHits[0]
            return PaperGroup(
                id: paperID,
                paper: paper,
                title: paper?.title ?? first.paperTitle,
                authors: paper?.authors ?? first.authors,
                hits: sortedHits,
                bestRank: first.rank
            )
        }
        .sorted { $0.bestRank < $1.bestRank }
    }

    var body: some View {
        Group {
            if isSearching && hits.isEmpty {
                ProgressView("Searching library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hits.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ForEach(groupedPapers) { group in
                        Section {
                            ForEach(group.hits) { hit in
                                Button {
                                    if let paper = group.paper {
                                        onSelectHit(paper, hit)
                                    }
                                } label: {
                                    hitRow(hit)
                                }
                                .buttonStyle(.plain)
                                .macOpenInWindowOnDoubleClick(group.paper?.id)
                                .disabled(group.paper == nil)
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                if !group.authors.isEmpty {
                                    Text(group.authors.prefix(3).joined(separator: ", "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .textCase(nil)
                            .padding(.vertical, 2)
                            .macRowPadding(4)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .macListLayout(maxWidth: 820)
            }
        }
    }

    private static var hitSpacing: CGFloat {
        #if targetEnvironment(macCatalyst)
        12
        #else
        10
        #endif
    }

    private func hitRow(_ hit: LibrarySearchHit) -> some View {
        HStack(alignment: .top, spacing: Self.hitSpacing) {
            Image(systemName: iconName(for: hit.source))
                .font(.caption)
                .foregroundStyle(iconColor(for: hit.source))
                .frame(width: 20, height: 20)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(sourceLabel(for: hit.source))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                highlightedSnippet(hit.snippet, range: hit.snippetMatchRange)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.vertical, 2)
        .macRowPadding(5)
        .contentShape(Rectangle())
    }

    private func iconName(for source: LibraryHitSource) -> String {
        switch source {
        case .metadata: "doc.text.magnifyingglass"
        case .content: "text.alignleft"
        case .note: "note.text"
        }
    }

    private func iconColor(for source: LibraryHitSource) -> Color {
        switch source {
        case .metadata: .secondary
        case .content: .accentColor
        case .note: .orange
        }
    }

    private func sourceLabel(for source: LibraryHitSource) -> String {
        switch source {
        case .metadata: "Title & Authors"
        case .content: "Paper Text"
        case .note: "Highlight Note"
        }
    }

    private func highlightedSnippet(_ snippet: String, range: Range<Int>?) -> Text {
        guard let range else {
            return Text(snippet)
        }
        var attr = AttributedString(snippet)
        let count = attr.characters.count
        let lo = max(0, min(range.lowerBound, count))
        let hi = max(lo, min(range.upperBound, count))
        if lo < hi {
            let start = attr.characters.index(attr.startIndex, offsetBy: lo)
            let end = attr.characters.index(attr.startIndex, offsetBy: hi)
            attr[start..<end].font = .subheadline.bold()
            attr[start..<end].backgroundColor = .yellow.opacity(0.32)
        }
        return Text(attr)
    }
}
