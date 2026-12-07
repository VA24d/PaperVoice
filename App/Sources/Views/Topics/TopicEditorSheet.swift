import PaperModel
import SwiftUI

private func parsePath(_ text: String) -> [String] {
    text.split(whereSeparator: { ">\u{203A}/".contains($0) })
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}

private func pathText(_ path: [String]) -> String { path.joined(separator: " > ") }

/// Edit one item's topics: up to three paths (one primary, two secondary), each written
/// "Field > Subtopic". Saving marks the item as user-set, so automatic runs leave it alone.
struct TopicEditorSheet: View {
    @Bindable var libraryStore: LibraryStore
    let paper: Paper

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [String] = []
    @State private var loaded = false

    private var existing: [[String]] {
        TopicIndex.flatten(libraryStore.topicTree).map(\.path).filter { $0.count <= 2 }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(rows.indices, id: \.self) { index in
                        HStack {
                            TextField(index == 0 ? "Main topic" : "Also in", text: $rows[index])
                                .textInputAutocapitalization(.words)
                                .autocorrectionDisabled()
                            Button(role: .destructive) {
                                rows.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove topic")
                        }
                    }
                    if rows.count < 3 {
                        Menu {
                            ForEach(existing, id: \.self) { path in
                                Button(TopicIndex.label(path)) { add(pathText(path)) }
                            }
                        } label: {
                            Label("Add Existing Topic", systemImage: "plus.circle")
                        }
                        .disabled(existing.isEmpty)
                        Button("Add New Topic", systemImage: "plus") { rows.append("") }
                    }
                } header: {
                    Text("Topics")
                } footer: {
                    Text("Write a path from a broad field to a subtopic, like \u{201C}Aerospace > Rocketry\u{201D}. The first row is the main topic.")
                }

                Section {
                    Button("Let PaperVoice Choose Again") {
                        libraryStore.setUserTopics([], for: paper.id)
                        libraryStore.topicService.paperImported(paper.id)
                        dismiss()
                    }
                } footer: {
                    Text(sourceNote)
                }
            }
            .macFormLayout()
            .navigationTitle("Edit Topics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        libraryStore.setUserTopics(rows.map(parsePath), for: paper.id)
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                rows = (paper.topics?.paths ?? []).map(pathText)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add(_ text: String) {
        if !rows.contains(text) { rows.append(text) }
    }

    private var sourceNote: String {
        switch paper.topics?.source {
        case .user: "These topics are yours. Automatic sorting will not change them."
        case .auto: "Sorted automatically with Apple Intelligence."
        case .autoGemini: "Sorted with Gemini."
        case .autoBasic: "Sorted by keywords. Apple Intelligence will refine this when it is available."
        case nil: "Not sorted yet."
        }
    }
}

/// Rename, move or merge one topic across the whole library. Affected items become user-set.
struct TopicNodeEditorSheet: View {
    @Bindable var libraryStore: LibraryStore
    let node: TopicNode

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var mergeTarget: TopicNode?

    private var mergeCandidates: [TopicNode] {
        TopicIndex.flatten(libraryStore.topicTree).filter {
            !TopicNormalizer.hasPrefix($0.path, node.path) && $0.depth < TopicNormalizer.maxDepth
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Path", text: $text)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                } header: {
                    Text("Rename or Move")
                } footer: {
                    Text("Change the last name to rename. Change the field to move it. \(node.count) \(node.count == 1 ? "item" : "items") and everything under this topic follow.")
                }

                if !mergeCandidates.isEmpty {
                    Section {
                        ForEach(mergeCandidates) { target in
                            Button {
                                mergeTarget = target
                            } label: {
                                HStack {
                                    Text(TopicIndex.label(target.path)).foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(target.count)").foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    } header: {
                        Text("Merge Into")
                    } footer: {
                        Text("Everything in \u{201C}\(node.name)\u{201D} moves into the topic you pick.")
                    }
                }
            }
            .macFormLayout()
            .navigationTitle(node.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let new = parsePath(text)
                        if !new.isEmpty { libraryStore.replaceTopicNode(node.path, with: new) }
                        dismiss()
                    }
                    .disabled(parsePath(text).isEmpty)
                }
            }
            .confirmationDialog(
                "Merge into \(mergeTarget.map { TopicIndex.label($0.path) } ?? "")?",
                isPresented: Binding(get: { mergeTarget != nil }, set: { if !$0 { mergeTarget = nil } }),
                titleVisibility: .visible
            ) {
                Button("Merge") {
                    if let target = mergeTarget { libraryStore.replaceTopicNode(node.path, with: target.path) }
                    dismiss()
                }
            }
            .onAppear { text = pathText(node.path) }
        }
        .presentationDetents([.medium, .large])
    }
}
