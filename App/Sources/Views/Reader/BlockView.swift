import PaperModel
import SwiftUI
import UIKit

struct BlockView: View {
    let block: Block
    let paperDirectory: URL
    let activeUtterance: Utterance?
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    var isCollapsibleHeading: Bool = false
    var isCollapsed: Bool = false
    var isFlashed: Bool = false
    var onToggleCollapse: (() -> Void)? = nil
    let onTapPlay: (Block) -> Void
    let onShowOriginalPage: (Int) -> Void
    let onOpenCrossRef: (String) -> Void
    var onAskAboutBlock: ((Block) -> Void)? = nil

    private var isBlockActive: Bool {
        activeUtterance?.blockID == block.id
    }

    private var supportsAskAboutThis: Bool {
        switch block.kind {
        case .paragraph, .table, .figure, .equation:
            return true
        case .heading, .list, .code, .reference:
            return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            blockContent
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(wholeBlockBackground)
        .contentShape(Rectangle())
        .onTapGesture {
            if isCollapsibleHeading, let onToggleCollapse {
                onToggleCollapse()
            } else {
                onTapPlay(block)
            }
        }
        .contextMenu {
            if isCollapsibleHeading, let onToggleCollapse {
                Button(
                    isCollapsed ? "Expand Section" : "Collapse Section",
                    systemImage: isCollapsed ? "chevron.down" : "chevron.right"
                ) {
                    onToggleCollapse()
                }
            }
            Button("Play from here", systemImage: "play.fill") {
                onTapPlay(block)
            }
            if supportsAskAboutThis, let onAskAboutBlock {
                Button("Ask about this", systemImage: "sparkles") {
                    onAskAboutBlock(block)
                }
            }
            if let pageIndex = block.pageIndex {
                Button("Show Original Page (\(pageIndex + 1))", systemImage: "doc.text.magnifyingglass") {
                    onShowOriginalPage(pageIndex)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if isBlockActive, let pageIndex = block.pageIndex {
                Button {
                    onShowOriginalPage(pageIndex)
                } label: {
                    Label("p.\(pageIndex + 1)", systemImage: "doc.text")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(4)
            }
        }
    }

    private var wholeBlockBackground: some View {
        let shouldTintBlock = isBlockActive && activeUtterance?.start == nil && activeUtterance?.end == nil
        return RoundedRectangle(cornerRadius: 10)
            .fill(isFlashed ? Color.accentColor.opacity(0.20) : (shouldTintBlock ? theme.blockHighlightBackgroundColor : .clear))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isFlashed ? Color.accentColor.opacity(0.65) : .clear, lineWidth: 1.5)
            )
            .animation(.easeInOut(duration: 0.25), value: isFlashed)
    }

    @ViewBuilder
    private var blockContent: some View {
        switch block.kind {
        case .heading(let level, let number, let text):
            headingView(level: level, number: number, text: text)

        case .paragraph(let inlines):
            ParagraphView(
                inlines: inlines,
                activeUtterance: isBlockActive ? activeUtterance : nil,
                isBlockActive: isBlockActive,
                theme: theme,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                footnotesByID: footnotesByID,
                onOpenCrossRef: onOpenCrossRef
            )

        case .list(let ordered, let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, itemInlines in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(ordered ? "\(idx + 1)." : "•")
                            .font(.system(size: fontSize, weight: .medium, design: .serif))
                            .foregroundStyle(theme.mutedTextColor)
                            .frame(minWidth: ordered ? 22 : 12, alignment: .trailing)

                        ParagraphView(
                            inlines: itemInlines,
                            itemIndex: idx,
                            activeUtterance: isBlockActive ? activeUtterance : nil,
                            isBlockActive: isBlockActive,
                            theme: theme,
                            fontSize: fontSize,
                            lineSpacing: lineSpacing,
                            footnotesByID: footnotesByID,
                            onOpenCrossRef: onOpenCrossRef
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

        case .equation(let equation):
            EquationView(
                equation: equation,
                paperDirectory: paperDirectory,
                isActive: isBlockActive,
                theme: theme,
                fontSize: fontSize
            )

        case .table(let table):
            TableView(
                table: table,
                paperDirectory: paperDirectory,
                activeUtterance: isBlockActive ? activeUtterance : nil,
                isBlockActive: isBlockActive,
                theme: theme,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                footnotesByID: footnotesByID,
                onOpenCrossRef: onOpenCrossRef
            )

        case .figure(let figure):
            FigureView(
                figure: figure,
                paperDirectory: paperDirectory,
                activeUtterance: isBlockActive ? activeUtterance : nil,
                isBlockActive: isBlockActive,
                theme: theme,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                footnotesByID: footnotesByID,
                onOpenCrossRef: onOpenCrossRef
            )

        case .code(let caption, let text):
            CodeView(
                caption: caption,
                text: text,
                activeUtterance: isBlockActive ? activeUtterance : nil,
                isBlockActive: isBlockActive,
                theme: theme,
                fontSize: fontSize,
                lineSpacing: lineSpacing,
                footnotesByID: footnotesByID,
                onOpenCrossRef: onOpenCrossRef
            )

        case .reference(let label, let content):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: max(13, fontSize * 0.85), weight: .semibold, design: .serif))
                        .foregroundStyle(theme.mutedTextColor)
                }
                ParagraphView(
                    inlines: content,
                    activeUtterance: isBlockActive ? activeUtterance : nil,
                    isBlockActive: isBlockActive,
                    theme: theme,
                    fontSize: max(14, fontSize * 0.88),
                    lineSpacing: max(2, lineSpacing - 2),
                    footnotesByID: footnotesByID,
                    onOpenCrossRef: onOpenCrossRef
                )
            }
        }
    }

    private func headingView(level: Int, number: String?, text: String) -> some View {
        let scale: Double = switch level {
        case 1: 1.28
        case 2: 1.13
        default: 1.03
        }
        let weight: Font.Weight = level <= 2 ? .bold : .semibold
        let fullTitle = if let number, !number.isEmpty {
            "\(number)  \(text)"
        } else {
            text
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            nonHyphenatedHeadingText(fullTitle)
                .font(.system(size: fontSize * scale, weight: weight, design: .serif))
                .foregroundStyle(theme.textColor)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isCollapsibleHeading {
                Image(systemName: "chevron.right")
                    .font(.system(size: max(12, fontSize * 0.65), weight: .semibold))
                    .foregroundStyle(theme.mutedTextColor)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .animation(.easeInOut(duration: 0.2), value: isCollapsed)
            }
        }
        .padding(.top, level == 1 ? 14 : 8)
        .padding(.bottom, 2)
        .padding(.horizontal, isBlockActive ? 6 : 0)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isBlockActive ? theme.highlightBackgroundColor : .clear)
        )
    }

    private func nonHyphenatedHeadingText(_ string: String) -> Text {
        var attr = AttributedString(string)
        let style = NSMutableParagraphStyle()
        style.hyphenationFactor = 0
        attr.uiKit.paragraphStyle = style
        return Text(attr)
    }
}
