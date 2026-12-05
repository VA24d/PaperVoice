import PaperModel
import SwiftUI

struct CodeView: View {
    let caption: [Inline]?
    let text: String
    let activeUtterance: Utterance?
    let isBlockActive: Bool
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    let onOpenCrossRef: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let caption, !caption.isEmpty {
                ParagraphView(
                    inlines: caption,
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
                    .fill(isBlockActive ? theme.blockHighlightBackgroundColor : theme.secondaryBackgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(theme.mutedTextColor.opacity(0.2), lineWidth: 1)
            )
        }
    }
}
