import PaperModel
import SwiftUI
import UIKit

struct TableView: View {
    let table: PaperModel.Table
    let paperDirectory: URL
    let activeUtterance: Utterance?
    let isBlockActive: Bool
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    let onOpenCrossRef: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let label = table.label, !label.isEmpty {
                Text(label)
                    .font(.system(size: max(14, fontSize * 0.85), weight: .semibold))
                    .foregroundStyle(theme.mutedTextColor)
            }

            if !table.caption.isEmpty {
                ParagraphView(
                    inlines: table.caption,
                    rowIndex: nil,
                    activeUtterance: isCaptionHighlighted ? activeUtterance : nil,
                    isBlockActive: isCaptionHighlighted,
                    theme: theme,
                    fontSize: max(14, fontSize * 0.88),
                    lineSpacing: max(2, lineSpacing - 2),
                    footnotesByID: footnotesByID,
                    onOpenCrossRef: onOpenCrossRef
                )
            }

            if !table.rows.isEmpty {
                ScrollView(.horizontal, showsIndicators: true) {
                    Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                        ForEach(Array(table.rows.enumerated()), id: \.offset) { rowIndex, row in
                            let isHeader = rowIndex < table.headerRowCount || row.allSatisfy(\.isHeader)
                            let isRowHighlighted = isRowActive(rowIndex)

                            GridRow {
                                ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                    ParagraphView(
                                        inlines: cell.content,
                                        rowIndex: rowIndex,
                                        activeUtterance: isRowHighlighted ? activeUtterance : nil,
                                        isBlockActive: isRowHighlighted,
                                        theme: theme,
                                        fontSize: max(13, fontSize * 0.82),
                                        lineSpacing: 2,
                                        footnotesByID: footnotesByID,
                                        fontDesign: .default,
                                        onOpenCrossRef: onOpenCrossRef
                                    )
                                    .fontWeight(isHeader || cell.isHeader ? .semibold : .regular)
                                    .gridCellColumns(max(1, cell.colSpan))
                                    .frame(maxWidth: 260, alignment: .leading)
                                }
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 6)
                            .background(rowBackground(isHeader: isHeader, isHighlighted: isRowHighlighted))

                            if rowIndex == max(0, table.headerRowCount - 1) && table.headerRowCount > 0 {
                                Divider()
                            } else if rowIndex < table.rows.count - 1 {
                                Divider().opacity(0.45)
                            }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(theme.secondaryBackgroundColor.opacity(0.45))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(theme.mutedTextColor.opacity(0.2), lineWidth: 1)
                    )
                }
            } else if let imagePath = table.imagePath,
                      let image = UIImage(contentsOfFile: paperDirectory.appendingPathComponent(imagePath).path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !table.notes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(table.notes.enumerated()), id: \.offset) { _, note in
                        ParagraphView(
                            inlines: note,
                            theme: theme,
                            fontSize: max(12, fontSize * 0.78),
                            lineSpacing: 2,
                            footnotesByID: footnotesByID,
                            onOpenCrossRef: onOpenCrossRef
                        )
                        .foregroundStyle(theme.mutedTextColor)
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isBlockActive && activeUtterance?.start == nil ? theme.blockHighlightBackgroundColor : .clear)
        )
    }

    private var isCaptionHighlighted: Bool {
        guard isBlockActive else { return false }
        return activeUtterance?.start?.row == nil
    }

    private func isRowActive(_ rowIndex: Int) -> Bool {
        guard isBlockActive else { return false }
        if let row = activeUtterance?.start?.row {
            return row == rowIndex
        }
        return false
    }

    private func rowBackground(isHeader: Bool, isHighlighted: Bool) -> Color {
        if isHighlighted {
            return theme.highlightBackgroundColor
        }
        if isHeader {
            return theme.secondaryBackgroundColor.opacity(0.85)
        }
        return .clear
    }
}
