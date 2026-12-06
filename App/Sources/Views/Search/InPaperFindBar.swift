import Annotations
import SwiftUI

struct InPaperFindBar: View {
    @Binding var query: String
    @Binding var options: PaperSearchOptions
    let results: [PaperSearchResult]
    @Binding var currentResultIndex: Int
    @Binding var showResultsList: Bool

    let onSelectResult: (Int) -> Void
    let onDismiss: () -> Void

    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.subheadline)

                    TextField("Find in paper, math, or tables…", text: $query)
                        .focused($isFieldFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit {
                            stepResult(delta: 1)
                        }
                        .accessibilityLabel("Find in paper")

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.08), in: Capsule())

                if !results.isEmpty {
                    Text("\(currentResultIndex + 1)/\(results.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 42)
                } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("0")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Button {
                    stepResult(delta: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(results.isEmpty)
                .accessibilityLabel("Previous match")

                Button {
                    stepResult(delta: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(results.isEmpty)
                .accessibilityLabel("Next match")

                Menu {
                    Toggle("Whole Word", isOn: $options.wholeWord)
                    Toggle("Case Sensitive", isOn: $options.caseSensitive)
                    Toggle("Expand Abbreviations", isOn: $options.expandAbbreviations)
                    Toggle("Include References", isOn: $options.includeReferences)
                    Divider()
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showResultsList.toggle()
                        }
                    } label: {
                        Label(
                            showResultsList ? "Hide Results List" : "Show All Results",
                            systemImage: "list.bullet"
                        )
                    }
                    .disabled(results.isEmpty)
                } label: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.subheadline)
                }
                .accessibilityLabel("Search options")

                Button("Done", action: onDismiss)
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if showResultsList && !results.isEmpty {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { idx, result in
                            Button {
                                currentResultIndex = idx
                                onSelectResult(idx)
                            } label: {
                                resultRow(result, isSelected: idx == currentResultIndex)
                            }
                            .buttonStyle(.plain)

                            if idx < results.count - 1 {
                                Divider().padding(.leading, 14)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .onAppear {
            isFieldFocused = true
        }
    }

    private func stepResult(delta: Int) {
        guard !results.isEmpty else { return }
        let next = (currentResultIndex + delta + results.count) % results.count
        currentResultIndex = next
        onSelectResult(next)
    }

    private func resultRow(_ result: PaperSearchResult, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let section = result.sectionTitle, !section.isEmpty {
                    Text(section)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let badge = sourceBadge(result) {
                    Text(badge)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }

            highlightedSnippetText(result.snippet, matchRange: result.snippetMatchRange)
                .font(.subheadline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
    }

    private func highlightedSnippetText(_ snippet: String, matchRange: Range<Int>) -> Text {
        var attr = AttributedString(snippet)
        let charsCount = attr.characters.count
        let lo = max(0, min(matchRange.lowerBound, charsCount))
        let hi = max(lo, min(matchRange.upperBound, charsCount))
        if lo < hi {
            let start = attr.characters.index(attr.startIndex, offsetBy: lo)
            let end = attr.characters.index(attr.startIndex, offsetBy: hi)
            attr[start..<end].font = .subheadline.bold()
            attr[start..<end].backgroundColor = .yellow.opacity(0.35)
        }
        return Text(attr)
    }

    private func sourceBadge(_ result: PaperSearchResult) -> String? {
        if result.matchedViaAbbreviation {
            return "Abbreviation"
        }
        switch result.source {
        case .equationLatex, .inlineMathLatex:
            return "LaTeX"
        case .equationSpoken, .inlineMathSpoken:
            return "Formula"
        case .tableCell(let r, let c):
            return "Table r\(r + 1)·c\(c + 1)"
        case .caption:
            return "Caption"
        case .footnote(_, let mark):
            return "Footnote \(mark)"
        case .reference:
            return "Reference"
        case .heading, .prose, .listItem, .code:
            return nil
        }
    }
}
