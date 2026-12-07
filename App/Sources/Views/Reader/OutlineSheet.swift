import SwiftUI

struct OutlineSheet: View {
    let entries: [OutlineEntry]
    let currentBlockID: String?
    let onSelect: (OutlineEntry) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "No Outline Available",
                        systemImage: "list.bullet.indent",
                        description: Text("No section headings were extracted for this paper.")
                    )
                } else {
                    List(entries) { entry in
                        Button {
                            dismiss()
                            onSelect(entry)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                if let number = entry.number, !number.isEmpty {
                                    Text(number)
                                        .font(.subheadline.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(entry.text)
                                    .font(entry.level <= 1 ? .headline : .body)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)

                                Spacer()

                                if let page = entry.pageIndex {
                                    Text("p.\(page + 1)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.leading, CGFloat(max(0, entry.level - 1) * 16))
                        }
                        .listRowBackground(
                            entry.id == currentBlockID ? Color.accentColor.opacity(0.12) : Color.clear
                        )
                    }
                    .listStyle(.plain)
                }
            }
            .macListLayout(maxWidth: 720)
            .navigationTitle("Contents")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
