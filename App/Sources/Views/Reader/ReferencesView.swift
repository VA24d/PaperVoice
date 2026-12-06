import Annotations
import PaperModel
import SwiftUI

struct ReferencesView: View {
    let blocks: [Block]
    let activeUtterance: Utterance?
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    var highlightSpansByBlockID: [String: [TextHighlightSpan]] = [:]
    var flashedBlockID: String? = nil
    let onTapBlock: (Block) -> Void
    let onShowOriginalPage: (Int) -> Void
    let onOpenCrossRef: (String) -> Void

    @State private var isExpanded = false

    private var containsActiveOrFlashedUtterance: Bool {
        if let flashedBlockID, blocks.contains(where: { $0.id == flashedBlockID }) {
            return true
        }
        guard let activeBlockID = activeUtterance?.blockID else { return false }
        return blocks.contains(where: { $0.id == activeBlockID })
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(blocks) { block in
                    if case .reference(let label, let content) = block.kind {
                        let isBlockActive = activeUtterance?.blockID == block.id
                        let isFlashed = flashedBlockID == block.id
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let label, !label.isEmpty {
                                Text(label)
                                    .font(.system(size: max(13, fontSize * 0.82), weight: .semibold, design: .serif))
                                    .foregroundStyle(theme.mutedTextColor)
                            }
                            ParagraphView(
                                inlines: content,
                                blockID: block.id,
                                activeUtterance: isBlockActive ? activeUtterance : nil,
                                isBlockActive: isBlockActive,
                                theme: theme,
                                fontSize: max(14, fontSize * 0.85),
                                lineSpacing: max(2, lineSpacing - 2),
                                footnotesByID: footnotesByID,
                                highlightSpans: highlightSpansByBlockID[block.id] ?? [],
                                onOpenCrossRef: onOpenCrossRef
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .id(block.id)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isFlashed ? Color.accentColor.opacity(0.20) : (isBlockActive ? theme.blockHighlightBackgroundColor : .clear))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onTapBlock(block)
                        }
                        .contextMenu {
                            Button("Play from here", systemImage: "play.fill") {
                                onTapBlock(block)
                            }
                            if let pageIndex = block.pageIndex {
                                Button("Show Original Page (\(pageIndex + 1))", systemImage: "doc.text.magnifyingglass") {
                                    onShowOriginalPage(pageIndex)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Text("References")
                    .font(.system(size: fontSize * 1.05, weight: .semibold, design: .serif))
                    .foregroundStyle(theme.textColor)
                Spacer()
                Text("\(blocks.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.mutedTextColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(theme.secondaryBackgroundColor))
            }
        }
        .tint(theme.mutedTextColor)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(theme.secondaryBackgroundColor.opacity(0.45))
        )
        .onChange(of: containsActiveOrFlashedUtterance) { _, shouldExpand in
            if shouldExpand && !isExpanded {
                isExpanded = true
            }
        }
    }
}
