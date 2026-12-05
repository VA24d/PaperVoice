import PaperModel
import SwiftUI

struct ParagraphView: View {
    let inlines: [Inline]
    var itemIndex: Int? = nil
    var rowIndex: Int? = nil
    var activeUtterance: Utterance?
    var isBlockActive: Bool = false
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    var fontDesign: Font.Design = .serif
    var onOpenCrossRef: (String) -> Void = { _ in }

    @State private var selectedFootnote: Footnote?

    var body: some View {
        renderedText
            .font(.system(size: fontSize, design: fontDesign))
            .lineSpacing(lineSpacing)
            .foregroundStyle(theme.textColor)
            .environment(\.openURL, OpenURLAction { url in
                handleURL(url)
            })
            .popover(item: $selectedFootnote) { footnote in
                FootnotePopoverView(
                    footnote: footnote,
                    theme: theme,
                    fontSize: max(15, fontSize - 2)
                )
                .presentationCompactAdaptation(.popover)
            }
    }

    private var renderedText: Text {
        var combined = Text("")
        var buffer = AttributedString()

        func flushBuffer() {
            if !buffer.characters.isEmpty {
                combined = Text("\(combined)\(Text(buffer))")
                buffer = AttributedString()
            }
        }

        for (idx, inline) in inlines.enumerated() {
            let display = inline.displayText
            let hlRange = highlightRange(forInlineAt: idx, displayCount: display.count)

            if case .math(let latex, _) = inline,
               let latex,
               !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let rendered = InlineMathCache.render(
                   latex: latex,
                   fontSize: CGFloat(fontSize * 0.98),
                   textColor: theme.uiTextColor,
                   highlightColor: hlRange != nil ? theme.uiHighlightColor : nil
               ) {
                flushBuffer()
                let mathSegment = Text(Image(uiImage: rendered.image))
                    .baselineOffset(-rendered.descent)
                combined = Text("\(combined)\(mathSegment)")
                continue
            }

            let segment = attributedSegment(for: inline, highlightRange: hlRange)
            buffer.append(segment)
        }

        flushBuffer()
        return combined
    }

    private func attributedSegment(for inline: Inline, highlightRange: Range<Int>?) -> AttributedString {
        var attr = AttributedString(inline.displayText)

        switch inline {
        case .text(_, let style):
            if style.contains(.monospace) {
                attr.font = .system(size: fontSize * 0.90, design: .monospaced)
            } else {
                var font = Font.system(size: fontSize, design: fontDesign)
                if style.contains(.bold) && style.contains(.italic) {
                    font = font.bold().italic()
                } else if style.contains(.bold) {
                    font = font.bold()
                } else if style.contains(.italic) {
                    font = font.italic()
                }
                if style.contains(.smallCaps) {
                    font = font.smallCaps()
                }
                if style.contains(.superscript) {
                    attr.font = .system(size: fontSize * 0.72, design: fontDesign)
                    attr.baselineOffset = fontSize * 0.30
                } else if style.contains(.subscript_) {
                    attr.font = .system(size: fontSize * 0.72, design: fontDesign)
                    attr.baselineOffset = -fontSize * 0.18
                } else {
                    attr.font = font
                }
            }

        case .math:
            attr.font = .system(size: fontSize, design: fontDesign).italic()

        case .citation:
            attr.foregroundColor = theme.mutedTextColor

        case .crossRef(_, let targetBlockID):
            attr.foregroundColor = .accentColor
            if let targetBlockID,
               let encoded = targetBlockID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let url = URL(string: "papervoice://crossref/\(encoded)") {
                attr.link = url
            }

        case .footnoteRef(let footnoteID, _):
            attr.font = .system(size: fontSize * 0.72, weight: .semibold, design: fontDesign)
            attr.baselineOffset = fontSize * 0.32
            attr.foregroundColor = .accentColor
            if let encoded = footnoteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let url = URL(string: "papervoice://footnote/\(encoded)") {
                attr.link = url
            }

        case .link(_, let urlString):
            attr.foregroundColor = .accentColor
            attr.underlineStyle = .single
            if let url = URL(string: urlString) {
                attr.link = url
            }
        }

        if let highlightRange, !attr.characters.isEmpty {
            let count = attr.characters.count
            let lo = max(0, min(highlightRange.lowerBound, count))
            let hi = max(lo, min(highlightRange.upperBound, count))
            if lo < hi {
                let startIdx = attr.characters.index(attr.startIndex, offsetBy: lo)
                let endIdx = attr.characters.index(attr.startIndex, offsetBy: hi)
                attr[startIdx..<endIdx].backgroundColor = theme.highlightBackgroundColor
            }
        }

        return attr
    }

    private func highlightRange(forInlineAt index: Int, displayCount: Int) -> Range<Int>? {
        guard isBlockActive, let utterance = activeUtterance else {
            return nil
        }

        guard let start = utterance.start, let end = utterance.end else {
            return 0..<displayCount
        }

        if start.item != itemIndex || end.item != itemIndex {
            return nil
        }
        if start.row != rowIndex || end.row != rowIndex {
            return nil
        }
        if index < start.inline || index > end.inline {
            return nil
        }

        let lo = (index == start.inline) ? max(0, min(start.offset, displayCount)) : 0
        let hi = (index == end.inline) ? max(0, min(end.offset, displayCount)) : displayCount
        return lo < hi ? lo..<hi : nil
    }

    private func handleURL(_ url: URL) -> OpenURLAction.Result {
        guard url.scheme == "papervoice" else {
            return .systemAction
        }
        let target = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        switch url.host {
        case "footnote":
            if let footnote = footnotesByID[target] {
                selectedFootnote = footnote
            }
            return .handled
        case "crossref":
            onOpenCrossRef(target)
            return .handled
        default:
            return .discarded
        }
    }
}

private struct FootnotePopoverView: View {
    let footnote: Footnote
    let theme: ReaderTheme
    let fontSize: Double

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Footnote \(footnote.mark)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.mutedTextColor)

                ParagraphView(
                    inlines: footnote.content,
                    theme: theme,
                    fontSize: fontSize,
                    lineSpacing: 4,
                    footnotesByID: [:]
                )
            }
            .padding()
        }
        .frame(maxWidth: 360, maxHeight: 280)
        .background(theme.backgroundColor)
    }
}
