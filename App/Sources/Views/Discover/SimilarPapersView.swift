import LinkImport
import PaperModel
import SwiftUI

/// Related works for a library paper: similar, cited by, references. Add uses the link importer.
struct SimilarPapersView: View {
    let paper: Paper
    let libraryStore: LibraryStore
    var linkService: LinkImportService

    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var relation: PaperRelation = .similar
    @State private var phase: Phase = .loading
    @State private var expanded: Set<String> = []
    @State private var addedIDs: Set<String> = []
    @State private var pendingAddID: String?

    enum Phase { case loading, loaded([SimilarPaper]), failed(SimilarError) }

    private var query: SimilarQuery {
        SimilarQuery(arxivID: paper.arxivID, title: paper.title, firstAuthor: paper.authors.first)
    }

    private var service: SimilarPapersService {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("similar-papers", isDirectory: true)
        return SimilarPapersService(cacheDirectory: caches)
    }

    private var library: LibraryIdentity {
        LibraryIdentity(arxivIDs: libraryStore.papers.compactMap(\.arxivID), titles: libraryStore.papers.map(\.title))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Relation", selection: $relation) {
                        Text("Similar").tag(PaperRelation.similar)
                        Text("Cited by").tag(PaperRelation.citedBy)
                        Text("References").tag(PaperRelation.references)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                statusBanner
                content
                Section {
                } footer: {
                    Text("This paper's ID or title is sent to Semantic Scholar and OpenAlex to find related work. Nothing else is shared.")
                }
            }
            .macListLayout(maxWidth: 720)
            .navigationTitle("Similar Papers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: relation) { await load() }
            .refreshable { await load(useCache: false) }
            .onChange(of: linkService.status) { _, new in
                if case .done = new, let id = pendingAddID { addedIDs.insert(id); pendingAddID = nil }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            Section { HStack { Spacer(); ProgressView("Finding related papers"); Spacer() }.padding(.vertical, 24) }
        case .failed(let error):
            Section {
                ContentUnavailableView {
                    Label(title(for: error), systemImage: error == .offline ? "wifi.slash" : "doc.text.magnifyingglass")
                } description: {
                    Text(error.errorDescription ?? "")
                } actions: {
                    if error != .notFound { Button("Try Again") { Task { await load(useCache: false) } } }
                }
            }
        case .loaded(let papers):
            Section {
                ForEach(papers) { row($0) }
            }
        }
    }

    @ViewBuilder private var statusBanner: some View {
        switch linkService.status {
        case .resolving, .downloading, .importing:
            Section { Label("Adding to library", systemImage: "arrow.down.circle") }
        case .failed(let e):
            Section { Label(e.errorDescription ?? "Failed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        default:
            EmptyView()
        }
    }

    private func title(for e: SimilarError) -> String {
        switch e {
        case .offline: "You're Offline"
        case .rateLimited: "Try Again Shortly"
        case .notFound: "No Related Papers"
        case .network: "Couldn't Load"
        }
    }

    private func row(_ p: SimilarPaper) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(p.title).font(.headline)
            if !p.authors.isEmpty {
                Text(authorLine(p.authors)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: 6) {
                Text([p.year.map(String.init), p.venue].compactMap { $0 }.joined(separator: " · "))
                if let c = p.citationCount, c > 0 { Text("· \(c) citations") }
            }
            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 8) {
                badge(p)
                if p.inLibrary || addedIDs.contains(p.id) { Label("In Library", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                Spacer()
                if let url = p.publisherURL { Button("Publisher", systemImage: "safari") { openURL(url) }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                if !(p.inLibrary || addedIDs.contains(p.id)), let link = p.linkText {
                    Button("Add") { pendingAddID = p.id; linkService.add(link, to: libraryStore) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                        .disabled(linkService.isBusy)
                }
            }
            if let abs = p.abstract, !abs.isEmpty {
                Button {
                    withAnimation { if expanded.contains(p.id) { expanded.remove(p.id) } else { expanded.insert(p.id) } }
                } label: {
                    Label(expanded.contains(p.id) ? "Hide abstract" : "Abstract", systemImage: expanded.contains(p.id) ? "chevron.up" : "chevron.down")
                        .font(.footnote)
                }
                .buttonStyle(.borderless)
                if expanded.contains(p.id) { Text(abs).font(.footnote) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private func badge(_ p: SimilarPaper) -> some View {
        let (text, color): (String, Color) = switch p.access {
        case .arxiv: ("arXiv", .blue)
        case .freePDF: ("Free PDF", .green)
        case .paywalled: ("Paywalled", .secondary)
        }
        return Text(text).font(.caption.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
    }

    private func authorLine(_ a: [String]) -> String {
        a.count > 3 ? a.prefix(3).joined(separator: ", ") + " et al." : a.joined(separator: ", ")
    }

    private func load(useCache: Bool = true) async {
        phase = .loading
        do {
            let r = try await service.papers(for: query, relation: relation, library: library, useCache: useCache)
            phase = .loaded(r)
        } catch let e as SimilarError {
            phase = .failed(e)
        } catch {
            phase = .failed(.network(error.localizedDescription))
        }
    }
}
