import Annotations
import PaperModel
import SwiftUI

struct CodeView: View {
    let caption: [Inline]?
    var blockID: String = ""
    let text: String
    let activeUtterance: Utterance?
    let isBlockActive: Bool
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    var wholeBlockAnnotations: [Annotation] = []
    var isSearchMatch: Bool = false
    var isCurrentSearchMatch: Bool = false
    let onOpenCrossRef: (String) -> Void

    private var cardBackgroundColor: Color {
        if isBlockActive {
            return theme.blockHighlightBackgroundColor
        }
        if isCurrentSearchMatch {
            return Color.orange.opacity(0.24)
        }
        if isSearchMatch {
            return Color.yellow.opacity(0.20)
        }
        if let primary = wholeBlockAnnotations.first, !primary.kind.isUnderline {
            return primary.kind.color.highlightFill(for: theme)
        }
        return theme.secondaryBackgroundColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let caption, !caption.isEmpty {
                ParagraphView(
                    inlines: caption,
                    blockID: blockID.isEmpty ? nil : blockID,
                    activeUtterance: activeUtterance,
                    isBlockActive: isBlockActive,
                    theme: theme,
                    fontSize: max(14, fontSize * 0.88),
                    lineSpacing: max(2, lineSpacing - 2),
                    footnotesByID: footnotesByID,
                    onOpenCrossRef: onOpenCrossRef
                )
                .fontWeight(.medium)
            }

            ScrollView(.horizontal, showsIndicators: true) {
                Text(text)
                    .font(.system(size: max(12, fontSize * 0.78), design: .monospaced))
                    .foregroundStyle(theme.textColor)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(cardBackgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        wholeBlockAnnotations.first?.kind.color.swatchColor.opacity(0.5)
                            ?? theme.mutedTextColor.opacity(0.2),
                        lineWidth: wholeBlockAnnotations.isEmpty ? 1 : 1.5
                    )
            )
        }
    }
}
