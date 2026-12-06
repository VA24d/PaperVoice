import Annotations
import PaperModel
import PencilKit
import SwiftUI
import UIKit

enum AnnotationFilterScope: String, CaseIterable, Identifiable {
    case all = "All"
    case withNotes = "Notes"
    case sketches = "Sketches"
    case underlines = "Underlines"

    var id: String { rawValue }
}

/// "Highlights & Notes" view: works either scoped to a single paper or across the entire library.
struct AnnotationsListView: View {
    let papers: [Paper]
    let scopedPaper: Paper?
    @Bindable var annotationStore: AnnotationStore
    let onJumpToAnnotation: (Paper, Annotation) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    @State private var searchQuery: String = ""
    @State private var selectedColorFilter: AnnotationColor? = nil
    @State private var selectedPaperFilterID: UUID? = nil
    @State private var filterScope: AnnotationFilterScope = .all
    @State private var editingTarget: EditingItem?
    @State private var copiedConfirmation = false

    private struct EditingItem: Identifiable {
        let id = UUID()
        let paper: Paper
        let annotation: Annotation
    }

    private var papersByID: [UUID: Paper] {
        Dictionary(uniqueKeysWithValues: papers.map { ($0.id, $0) })
    }

    private var baseAnnotations: [(paper: Paper, annotation: Annotation)] {
        if let scopedPaper {
            return annotationStore.annotations(for: scopedPaper.id).map { (scopedPaper, $0) }
        }
        return papers.flatMap { paper in
            annotationStore.annotations(for: paper.id).map { (paper, $0) }
        }
    }

    private var filteredEntries: [(paper: Paper, annotation: Annotation)] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return baseAnnotations.filter { pair in
            let item = pair.annotation

            if let selectedPaperFilterID, pair.paper.id != selectedPaperFilterID {
                return false
            }
            if let selectedColorFilter, item.kind.color != selectedColorFilter {
                return false
            }
            switch filterScope {
            case .all:
                break
            case .withNotes:
                let hasText = !(item.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if !hasText { return false }
            case .sketches:
                if item.drawingData?.isEmpty != false { return false }
            case .underlines:
                if !item.kind.isUnderline { return false }
            }

            if !query.isEmpty {
                let haystack = [
                    item.anchor.textQuote.exact,
                    item.note ?? "",
                    item.tags.joined(separator: " "),
                    item.anchor.sectionHint ?? "",
                    pair.paper.title
                ].joined(separator: " ").lowercased()
                if !haystack.contains(query) {
                    return false
                }
            }
            return true
        }
        .sorted { $0.annotation.updatedAt > $1.annotation.updatedAt }
    }

    private var markdownToExport: String {
        if let scopedPaper {
            let items = filteredEntries.map(\.annotation)
            return MarkdownExporter.export(paper: scopedPaper, annotations: items)
        }
        if let selectedPaperFilterID, let targetPaper = papersByID[selectedPaperFilterID] {
            let items = filteredEntries.map(\.annotation)
            return MarkdownExporter.export(paper: targetPaper, annotations: items)
        }
        let grouped = Dictionary(grouping: filteredEntries, by: \.paper.id)
        return papers.compactMap { paper in
            guard let items = grouped[paper.id], !items.isEmpty else { return nil }
            return MarkdownExporter.export(paper: paper, annotations: items.map(\.annotation))
        }.joined(separator: "\n---\n\n")
    }

    var body: some View {
        let entries = filteredEntries
        return VStack(spacing: 0) {
            filterHeader

            if entries.isEmpty {
                ContentUnavailableView(
                    baseAnnotations.isEmpty ? "No Highlights Yet" : "No Matching Annotations",
                    systemImage: "highlighter",
                    description: Text(baseAnnotations.isEmpty
                        ? "Tap any sentence, formula, or table cell while reading to highlight it or add a note."
                        : "Try clearing your search or color filter.")
                )
            } else {
                List {
                    ForEach(entries, id: \.annotation.id) { entry in
                        annotationRow(paper: entry.paper, annotation: entry.annotation)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    annotationStore.deleteAnnotation(id: entry.annotation.id, paper: entry.paper)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    editingTarget = EditingItem(paper: entry.paper, annotation: entry.annotation)
                                } label: {
                                    Label("Note", systemImage: "square.and.pencil")
                                }
                                .tint(.accentColor)
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
        .task(id: papers.map(\.id)) {
            if let scopedPaper {
                annotationStore.loadAnnotations(for: scopedPaper)
            } else {
                annotationStore.loadAllAnnotations(for: papers)
            }
        }
        .navigationTitle(scopedPaper == nil ? "Highlights & Notes" : "Paper Highlights")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchQuery, prompt: "Search highlights, notes, tags")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !filteredEntries.isEmpty {
                    Menu {
                        ShareLink(
                            item: markdownToExport,
                            subject: Text(scopedPaper?.title ?? "PaperVoice Highlights"),
                            preview: SharePreview("Highlights.md")
                        ) {
                            Label("Share Markdown", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            UIPasteboard.general.string = markdownToExport
                            copiedConfirmation = true
                        } label: {
                            Label("Copy Markdown", systemImage: "doc.on.doc")
                        }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .alert("Copied Markdown", isPresented: $copiedConfirmation) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Highlights and notes copied to clipboard as Markdown.")
        }
        .sheet(item: $editingTarget) { item in
            NoteEditorSheet(
                excerpt: item.annotation.anchor.textQuote.exact,
                annotation: item.annotation,
                onSave: { updated in
                    annotationStore.upsert(updated, paper: item.paper)
                },
                onDelete: {
                    annotationStore.deleteAnnotation(id: item.annotation.id, paper: item.paper)
                }
            )
        }
    }

    private var filterHeader: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // Scope pills
                    ForEach(AnnotationFilterScope.allCases) { scope in
                        Button {
                            filterScope = scope
                        } label: {
                            Text(scope.rawValue)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    filterScope == scope ? Color.accentColor : Color.secondary.opacity(0.14),
                                    in: Capsule()
                                )
                                .foregroundStyle(filterScope == scope ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }

                    Divider().frame(height: 18)

                    // Color swatches
                    Button {
                        selectedColorFilter = nil
                    } label: {
                        Text("Any Color")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                selectedColorFilter == nil ? Color.primary.opacity(0.14) : Color.clear,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(AnnotationColor.allCases) { color in
                        let isSelected = selectedColorFilter == color
                        Button {
                            selectedColorFilter = isSelected ? nil : color
                        } label: {
                            Circle()
                                .fill(color.swatchColor)
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle()
                                        .strokeBorder(.primary, lineWidth: isSelected ? 2 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Filter by \(color.displayName)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }

            if scopedPaper == nil && papers.count > 1 {
                HStack {
                    Picker("Paper", selection: $selectedPaperFilterID) {
                        Text("All Papers").tag(Optional<UUID>.none)
                        ForEach(papers) { paper in
                            Text(paper.title).lineLimit(1).tag(Optional(paper.id))
                        }
                    }
                    .pickerStyle(.menu)
                    Spacer()
                    Text("\(filteredEntries.count) item\(filteredEntries.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }
        }
        .background(Color(.secondarySystemBackground).opacity(0.55))
    }

    private func annotationRow(paper: Paper, annotation: Annotation) -> some View {
        Button {
            onJumpToAnnotation(paper, annotation)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(annotation.kind.color.swatchColor)
                    .frame(width: 4)

                VStack(alignment: .leading, spacing: 6) {
                    if scopedPaper == nil {
                        Text(paper.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if let section = annotation.anchor.sectionHint, !section.isEmpty {
                        Text(section)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }

                    Text(annotation.anchor.textQuote.exact)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)

                    if let note = annotation.note, !note.isEmpty {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let drawingData = annotation.drawingData,
                       let drawing = try? PKDrawing(data: drawingData),
                       !drawing.bounds.isEmpty {
                        let rect = drawing.bounds.insetBy(dx: -8, dy: -8)
                        let img = drawing.image(from: rect, scale: displayScale)
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 90)
                            .padding(4)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 8) {
                        Label(
                            annotation.kind.isUnderline ? "Underline" : "Highlight",
                            systemImage: annotation.kind.isUnderline ? "underline" : "highlighter"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                        if !annotation.tags.isEmpty {
                            Text(annotation.tags.map { "#\($0)" }.joined(separator: " "))
                                .font(.caption2)
                                .foregroundStyle(.tint)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(annotation.updatedAt, style: .relative)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                onJumpToAnnotation(paper, annotation)
            } label: {
                Label("Jump to Location", systemImage: "arrow.forward.circle")
            }

            Button {
                editingTarget = EditingItem(paper: paper, annotation: annotation)
            } label: {
                Label("Edit Note & Sketch", systemImage: "square.and.pencil")
            }

            Button {
                UIPasteboard.general.string = annotation.anchor.textQuote.exact
            } label: {
                Label("Copy Excerpt", systemImage: "doc.on.doc")
            }

            Button(role: .destructive) {
                annotationStore.deleteAnnotation(id: annotation.id, paper: paper)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}
