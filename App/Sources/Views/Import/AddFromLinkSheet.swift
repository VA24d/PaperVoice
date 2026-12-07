import LinkImport
import SwiftUI
import UniformTypeIdentifiers

/// "Add from Link": paste an arXiv, ACM, IEEE or DOI link and import the paper.
struct AddFromLinkSheet: View {
    let libraryStore: LibraryStore
    var service: LinkImportService
    /// Called when the user picks "Choose PDF from Files" after a paywall result.
    var onChooseFromFiles: (() -> Void)?
    var initialText: String = ""

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var text = ""
    @FocusState private var focused: Bool

    private var target: LinkTarget? { LinkImportService.classify(text) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("Link, DOI or arXiv ID", text: $text, axis: .vertical)
                            .lineLimit(1...3)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .focused($focused)
                            .onSubmit(add)
                            .disabled(service.isBusy)
                        PasteButton(payloadType: String.self) { strings in
                            if let s = strings.first { Task { @MainActor in text = s.trimmingCharacters(in: .whitespacesAndNewlines) } }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                    }
                } footer: {
                    if !text.isEmpty, target == nil {
                        Label("This doesn't look like a paper link.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button(action: add) {
                        HStack {
                            Text("Add to Library")
                            Spacer()
                            if service.isBusy { ProgressView() }
                        }
                    }
                    .disabled(target == nil || service.isBusy)
                }

                statusSection

                Section("Examples") {
                    example("arXiv", "arxiv.org/abs/2504.04699")
                    example("ACM", "dl.acm.org/doi/10.1145/3597503.3639121")
                    example("IEEE", "ieeexplore.ieee.org/document/10172812")
                    example("DOI", "doi:10.1007/s10664-020-09800-1")
                }

                Section {
                } footer: {
                    Text("Only papers with a free copy can be added. arXiv papers import with real tables and equations.")
                }
            }
            .macFormLayout()
            .navigationTitle("Add from Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { service.cancel(); dismiss() }
                }
            }
            .task { prefill() }
            .onChange(of: service.status) { _, new in
                if case .done = new {
                    Task { try? await Task.sleep(for: .seconds(0.8)); service.reset(); dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private var statusSection: some View {
        switch service.status {
        case .idle:
            EmptyView()
        case .resolving:
            Section { Label("Finding a free copy", systemImage: "magnifyingglass") }
        case .downloading(let host):
            Section { Label(host.isEmpty ? "Downloading" : "Downloading from \(host)", systemImage: "arrow.down.circle") }
        case .importing(let name):
            Section { Label("Importing \(name)", systemImage: "square.and.arrow.down") }
        case .done(let name):
            Section { Label("Added \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        case .failed(let error):
            Section {
                Label(error.errorDescription ?? "Failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                if case .paywalled(let publisher) = error {
                    if let publisher {
                        Button("Open the publisher page") { openURL(publisher) }
                    }
                    if let onChooseFromFiles {
                        Button("Choose PDF from Files") { dismiss(); onChooseFromFiles() }
                    }
                }
            }
        }
    }

    private func example(_ label: String, _ value: String) -> some View {
        Button {
            text = value
            focused = false
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                Text(value).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private func add() {
        guard target != nil else { return }
        focused = false
        service.add(text, to: libraryStore)
    }

    /// Fills from a shared link first, then from the clipboard when it already looks like a paper link.
    /// `detectPatterns` avoids the paste banner when the clipboard holds no URL.
    private func prefill() {
        service.reset()
        if !initialText.isEmpty { text = initialText; return }
        guard text.isEmpty else { return }
        UIPasteboard.general.detectPatterns(for: [.probableWebURL]) { result in
            guard case .success(let found) = result, found.contains(.probableWebURL) else {
                Task { @MainActor in focused = true }
                return
            }
            Task { @MainActor in
                if let s = UIPasteboard.general.string, LinkImportService.classify(s) != nil { text = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                else { focused = true }
            }
        }
    }
}
