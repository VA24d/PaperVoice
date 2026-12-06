import Annotations
import PaperModel
import SwiftUI
import UIKit

struct TextHighlightSpan: Identifiable, Equatable {
    enum Source: Equatable {
        case annotation(UUID, AnnotationKind)
        /// An issue the author flagged to fix; drawn red (open) or muted (resolved), never in a highlight colour.
        case issue(UUID, resolved: Bool)
        case searchMatch(isCurrent: Bool)

        static func forAnnotation(_ annotation: Annotation) -> Source {
            if let issue = annotation.issue {
                return .issue(annotation.id, resolved: issue.status == .resolved)
            }
            return .annotation(annotation.id, annotation.kind)
        }
    }

    let id: String
    let startInline: Int
    let startOffset: Int
    let endInline: Int
    let endOffset: Int
    let source: Source
}

struct ParagraphView: View {
    let inlines: [Inline]
    var itemIndex: Int? = nil
    var rowIndex: Int? = nil
    var columnIndex: Int? = nil
    var blockID: String? = nil
    var activeUtterance: Utterance? = nil
    var isBlockActive: Bool = false
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    var fontDesign: Font.Design = .serif
    var highlightSpans: [TextHighlightSpan] = []
    var doubleTapToHighlight: Bool = false
    var isPencilEraserActive: Bool = false
    var onOpenCrossRef: (String) -> Void = { _ in }
    var onTapSentence: ((TextPosition, CGRect) -> Void)? = nil
    var onDoubleTapSentence: ((TextPosition) -> Void)? = nil
    var onTapExistingAnnotation: ((UUID, CGRect) -> Void)? = nil
    var onHighlightRange: ((TextPosition, TextPosition, AnnotationKind?, Bool) -> Void)? = nil
    var onPencilTapSentence: ((TextPosition) -> Void)? = nil
    var onPencilStrokeRange: ((TextPosition, TextPosition) -> Void)? = nil
    var onCopyLatex: ((String) -> Void)? = nil

    @State private var selectedFootnote: Footnote?

    private var useInteractiveTextView: Bool {
        blockID != nil
    }

    var body: some View {
        Group {
            if useInteractiveTextView {
                InteractiveParagraphTextView(
                    inlines: inlines,
                    itemIndex: itemIndex,
                    rowIndex: rowIndex,
                    columnIndex: columnIndex,
                    activeUtterance: activeUtterance,
                    isBlockActive: isBlockActive,
                    theme: theme,
                    fontSize: fontSize,
                    lineSpacing: lineSpacing,
                    fontDesign: fontDesign,
                    highlightSpans: highlightSpans,
                    doubleTapToHighlight: doubleTapToHighlight,
                    isPencilEraserActive: isPencilEraserActive,
                    onHandleURL: handleURL,
                    onTapSentence: onTapSentence,
                    onDoubleTapSentence: onDoubleTapSentence,
                    onTapExistingAnnotation: onTapExistingAnnotation,
                    onHighlightRange: onHighlightRange,
                    onPencilTapSentence: onPencilTapSentence,
                    onPencilStrokeRange: onPencilStrokeRange,
                    onCopyLatex: onCopyLatex
                )
            } else {
                renderedText
                    .font(.system(size: fontSize, design: fontDesign))
                    .lineSpacing(lineSpacing)
                    .foregroundStyle(theme.textColor)
                    .environment(\.openURL, OpenURLAction { url in
                        handleURL(url)
                    })
            }
        }
        .popover(item: $selectedFootnote) { footnote in
            FootnotePopoverView(
                footnote: footnote,
                theme: theme,
                fontSize: max(15, fontSize - 2)
            )
            .presentationCompactAdaptation(.popover)
        }
    }

    // MARK: - Lightweight SwiftUI Fallback (used in footnote popovers)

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
            let hlRange = activeUtteranceRange(forInlineAt: idx, displayCount: display.count)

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

    private func activeUtteranceRange(forInlineAt index: Int, displayCount: Int) -> Range<Int>? {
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

// MARK: - Interactive UIKit Paragraph View (Selection, Pencil, Hover, Highlights)

private struct InlineMappingEntry {
    let inlineIndex: Int
    let inline: Inline
    let utf16Range: NSRange
    let displayCount: Int
    let isMath: Bool
    let latex: String?
}

private struct RenderedAnnotationSlice {
    let annotationID: UUID
    let utf16Range: NSRange
}

private struct InteractiveParagraphTextView: UIViewRepresentable {
    let inlines: [Inline]
    let itemIndex: Int?
    let rowIndex: Int?
    let columnIndex: Int?
    let activeUtterance: Utterance?
    let isBlockActive: Bool
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let fontDesign: Font.Design
    let highlightSpans: [TextHighlightSpan]
    let doubleTapToHighlight: Bool
    let isPencilEraserActive: Bool
    let onHandleURL: (URL) -> OpenURLAction.Result
    let onTapSentence: ((TextPosition, CGRect) -> Void)?
    let onDoubleTapSentence: ((TextPosition) -> Void)?
    let onTapExistingAnnotation: ((UUID, CGRect) -> Void)?
    let onHighlightRange: ((TextPosition, TextPosition, AnnotationKind?, Bool) -> Void)?
    let onPencilTapSentence: ((TextPosition) -> Void)?
    let onPencilStrokeRange: ((TextPosition, TextPosition) -> Void)?
    let onCopyLatex: ((String) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ReaderParagraphUITextView {
        let tv = ReaderParagraphUITextView()
        tv.backgroundColor = .clear
        tv.isOpaque = false
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.dataDetectorTypes = []
        tv.delegate = context.coordinator
        tv.setContentHuggingPriority(.required, for: .vertical)
        tv.setContentCompressionResistancePriority(.required, for: .vertical)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.linkTextAttributes = [
            .foregroundColor: theme.uiAccentColor
        ]
        tv.tintColor = theme.uiAccentColor

        context.coordinator.attachGestures(to: tv)
        updateText(in: tv, coordinator: context.coordinator)
        return tv
    }

    func updateUIView(_ uiView: ReaderParagraphUITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateGestureConfiguration()
        uiView.linkTextAttributes = [.foregroundColor: theme.uiAccentColor]
        uiView.tintColor = theme.uiAccentColor
        updateText(in: uiView, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ReaderParagraphUITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitting.height))
    }

    private func updateText(in textView: ReaderParagraphUITextView, coordinator: Coordinator) {
        let build = buildAttributedString()
        coordinator.inlineEntries = build.entries
        coordinator.annotationSlices = build.annotationSlices

        if textView.attributedText != build.attributedString {
            let savedSelection = textView.selectedRange
            coordinator.isProgrammaticSelectionUpdate = true
            textView.attributedText = build.attributedString
            if savedSelection.location != NSNotFound,
               NSMaxRange(savedSelection) <= build.attributedString.length {
                textView.selectedRange = savedSelection
            }
            coordinator.isProgrammaticSelectionUpdate = false
        }
    }

    private struct BuiltText {
        let attributedString: NSAttributedString
        let entries: [InlineMappingEntry]
        let annotationSlices: [RenderedAnnotationSlice]
    }

    private func buildAttributedString() -> BuiltText {
        let result = NSMutableAttributedString()
        var entries: [InlineMappingEntry] = []
        var annotationSlices: [RenderedAnnotationSlice] = []

        let baseColor = theme.uiTextColor
        let mutedColor = theme.uiMutedTextColor

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = CGFloat(lineSpacing)

        for (idx, inline) in inlines.enumerated() {
            let display = inline.displayText
            let displayCount = display.count
            let activeRange = activeUtteranceRange(forInlineAt: idx, displayCount: displayCount)
            let overlappingSpans = spansForInline(at: idx, displayCount: displayCount)

            let inlineMathHighlight: UIColor? = {
                if activeRange != nil { return theme.uiHighlightColor }
                for span in overlappingSpans {
                    switch span.source {
                    case .searchMatch(let isCurrent):
                        return isCurrent ? theme.uiSearchCurrentMatchColor : theme.uiSearchMatchColor
                    case .annotation(_, let kind):
                        return kind.color.uiHighlightFill(for: theme)
                    case .issue(_, let resolved):
                        return resolved ? nil : IssueStyle.uiFill
                    }
                }
                return nil
            }()

            let utf16Start = result.length

            if case .math(let latex, _) = inline,
               let latex,
               !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let rendered = InlineMathCache.render(
                   latex: latex,
                   fontSize: CGFloat(fontSize * 0.98),
                   textColor: baseColor,
                   highlightColor: inlineMathHighlight
               ) {
                let attachment = NSTextAttachment()
                attachment.image = rendered.image
                attachment.bounds = CGRect(
                    x: 0,
                    y: -rendered.descent,
                    width: rendered.image.size.width,
                    height: rendered.image.size.height
                )
                let attr = NSMutableAttributedString(attachment: attachment)
                attr.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: attr.length))

                // If underline annotation covers this formula, underline the attachment too.
                for span in overlappingSpans {
                    if case .issue(let id, let resolved) = span.source {
                        attr.addAttributes([
                            .underlineStyle: IssueStyle.underlineStyle(resolved: resolved),
                            .underlineColor: IssueStyle.uiColor(resolved: resolved)
                        ], range: NSRange(location: 0, length: attr.length))
                        annotationSlices.append(RenderedAnnotationSlice(
                            annotationID: id,
                            utf16Range: NSRange(location: utf16Start, length: attr.length)
                        ))
                    }
                    if case .annotation(let id, let kind) = span.source {
                        if kind.isUnderline {
                            attr.addAttributes([
                                .underlineStyle: NSUnderlineStyle.thick.rawValue,
                                .underlineColor: kind.color.uiColor
                            ], range: NSRange(location: 0, length: attr.length))
                        }
                        annotationSlices.append(RenderedAnnotationSlice(
                            annotationID: id,
                            utf16Range: NSRange(location: utf16Start, length: attr.length)
                        ))
                    }
                }

                result.append(attr)
                entries.append(InlineMappingEntry(
                    inlineIndex: idx,
                    inline: inline,
                    utf16Range: NSRange(location: utf16Start, length: attr.length),
                    displayCount: displayCount,
                    isMath: true,
                    latex: latex
                ))
                continue
            }

            let segmentAttr = NSMutableAttributedString(string: display)
            let fullRange = NSRange(location: 0, length: segmentAttr.length)
            segmentAttr.addAttribute(.paragraphStyle, value: paragraphStyle, range: fullRange)
            segmentAttr.addAttribute(.foregroundColor, value: baseColor, range: fullRange)

            switch inline {
            case .text(_, let style):
                let font = resolveUIFont(style: style)
                segmentAttr.addAttribute(.font, value: font, range: fullRange)
                if style.contains(.superscript) {
                    segmentAttr.addAttribute(.baselineOffset, value: CGFloat(fontSize * 0.30), range: fullRange)
                } else if style.contains(.subscript_) {
                    segmentAttr.addAttribute(.baselineOffset, value: CGFloat(-fontSize * 0.18), range: fullRange)
                }

            case .math:
                segmentAttr.addAttribute(.font, value: resolveUIFont(style: [.italic]), range: fullRange)

            case .citation:
                segmentAttr.addAttribute(.font, value: resolveUIFont(style: []), range: fullRange)
                segmentAttr.addAttribute(.foregroundColor, value: mutedColor, range: fullRange)

            case .crossRef(_, let targetBlockID):
                segmentAttr.addAttribute(.font, value: resolveUIFont(style: []), range: fullRange)
                segmentAttr.addAttribute(.foregroundColor, value: theme.uiAccentColor, range: fullRange)
                if let targetBlockID,
                   let encoded = targetBlockID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                   let url = URL(string: "papervoice://crossref/\(encoded)") {
                    segmentAttr.addAttribute(.link, value: url, range: fullRange)
                }

            case .footnoteRef(let footnoteID, _):
                let fnFont = uiFont(size: CGFloat(fontSize * 0.72), weight: .semibold, design: fontDesign)
                segmentAttr.addAttribute(.font, value: fnFont, range: fullRange)
                segmentAttr.addAttribute(.baselineOffset, value: CGFloat(fontSize * 0.32), range: fullRange)
                segmentAttr.addAttribute(.foregroundColor, value: theme.uiAccentColor, range: fullRange)
                if let encoded = footnoteID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                   let url = URL(string: "papervoice://footnote/\(encoded)") {
                    segmentAttr.addAttribute(.link, value: url, range: fullRange)
                }

            case .link(_, let urlString):
                segmentAttr.addAttribute(.font, value: resolveUIFont(style: []), range: fullRange)
                segmentAttr.addAttribute(.foregroundColor, value: theme.uiAccentColor, range: fullRange)
                segmentAttr.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: fullRange)
                if let url = URL(string: urlString) {
                    segmentAttr.addAttribute(.link, value: url, range: fullRange)
                }
            }

            // Apply persistent annotation highlights / underlines
            for span in overlappingSpans {
                if let nsRange = localNSRange(forInline: display, span: span, atIndex: idx) {
                    switch span.source {
                    case .annotation(let id, let kind):
                        if kind.isUnderline {
                            segmentAttr.addAttributes([
                                .underlineStyle: NSUnderlineStyle.thick.rawValue,
                                .underlineColor: kind.color.uiColor
                            ], range: nsRange)
                        } else {
                            segmentAttr.addAttribute(
                                .backgroundColor,
                                value: kind.color.uiHighlightFill(for: theme),
                                range: nsRange
                            )
                        }
                        annotationSlices.append(RenderedAnnotationSlice(
                            annotationID: id,
                            utf16Range: NSRange(location: utf16Start + nsRange.location, length: nsRange.length)
                        ))
                    case .issue(let id, let resolved):
                        segmentAttr.addAttributes([
                            .underlineStyle: IssueStyle.underlineStyle(resolved: resolved),
                            .underlineColor: IssueStyle.uiColor(resolved: resolved)
                        ], range: nsRange)
                        if !resolved {
                            segmentAttr.addAttribute(.backgroundColor, value: IssueStyle.uiFill, range: nsRange)
                        }
                        annotationSlices.append(RenderedAnnotationSlice(
                            annotationID: id,
                            utf16Range: NSRange(location: utf16Start + nsRange.location, length: nsRange.length)
                        ))
                    case .searchMatch(let isCurrent):
                        segmentAttr.addAttribute(
                            .backgroundColor,
                            value: isCurrent
                                ? theme.uiSearchCurrentMatchColor
                                : theme.uiSearchMatchColor,
                            range: nsRange
                        )
                    }
                }
            }

            // Active speech utterance highlight sits on top
            if let activeRange,
               let nsRange = localNSRange(in: display, charRange: activeRange) {
                segmentAttr.addAttribute(.backgroundColor, value: theme.uiHighlightColor, range: nsRange)
            }

            let isMathInline: Bool = {
                if case .math = inline { return true }
                return false
            }()
            let mathLatex: String? = {
                if case .math(let l, _) = inline { return l }
                return nil
            }()

            result.append(segmentAttr)
            entries.append(InlineMappingEntry(
                inlineIndex: idx,
                inline: inline,
                utf16Range: NSRange(location: utf16Start, length: segmentAttr.length),
                displayCount: displayCount,
                isMath: isMathInline,
                latex: mathLatex
            ))
        }

        return BuiltText(attributedString: result, entries: entries, annotationSlices: annotationSlices)
    }

    private func spansForInline(at index: Int, displayCount: Int) -> [TextHighlightSpan] {
        highlightSpans.filter { span in
            index >= span.startInline && index <= span.endInline && displayCount > 0
        }
    }

    private func localNSRange(forInline display: String, span: TextHighlightSpan, atIndex index: Int) -> NSRange? {
        let count = display.count
        let lo = (index == span.startInline) ? max(0, min(span.startOffset, count)) : 0
        let hi = (index == span.endInline) ? max(0, min(span.endOffset, count)) : count
        guard lo < hi else { return nil }
        return localNSRange(in: display, charRange: lo..<hi)
    }

    private func localNSRange(in string: String, charRange: Range<Int>) -> NSRange? {
        guard charRange.lowerBound >= 0, charRange.upperBound <= string.count, charRange.lowerBound < charRange.upperBound else {
            return nil
        }
        let startIdx = string.index(string.startIndex, offsetBy: charRange.lowerBound)
        let endIdx = string.index(string.startIndex, offsetBy: charRange.upperBound)
        return NSRange(startIdx..<endIdx, in: string)
    }

    private func activeUtteranceRange(forInlineAt index: Int, displayCount: Int) -> Range<Int>? {
        guard isBlockActive, let utterance = activeUtterance else {
            return nil
        }
        guard let start = utterance.start, let end = utterance.end else {
            return 0..<displayCount
        }
        if start.item != itemIndex || end.item != itemIndex { return nil }
        if start.row != rowIndex || end.row != rowIndex { return nil }
        if index < start.inline || index > end.inline { return nil }

        let lo = (index == start.inline) ? max(0, min(start.offset, displayCount)) : 0
        let hi = (index == end.inline) ? max(0, min(end.offset, displayCount)) : displayCount
        return lo < hi ? lo..<hi : nil
    }

    private func resolveUIFont(style: InlineStyle) -> UIFont {
        if style.contains(.monospace) {
            return UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize * 0.90), weight: .regular)
        }
        let size: CGFloat = (style.contains(.superscript) || style.contains(.subscript_))
            ? CGFloat(fontSize * 0.72)
            : CGFloat(fontSize)
        let weight: UIFont.Weight = style.contains(.bold) ? .bold : .regular
        let base = uiFont(size: size, weight: weight, design: fontDesign)
        var traits = base.fontDescriptor.symbolicTraits
        if style.contains(.italic) { traits.insert(.traitItalic) }
        if style.contains(.bold) { traits.insert(.traitBold) }
        if let desc = base.fontDescriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: desc, size: size)
        }
        return base
    }

    private func uiFont(size: CGFloat, weight: UIFont.Weight, design: Font.Design) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let uiDesign: UIFontDescriptor.SystemDesign = switch design {
        case .serif: .serif
        case .monospaced: .monospaced
        case .rounded: .rounded
        default: .default
        }
        if let desc = base.fontDescriptor.withDesign(uiDesign) {
            return UIFont(descriptor: desc, size: size)
        }
        return base
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: InteractiveParagraphTextView
        var inlineEntries: [InlineMappingEntry] = []
        var annotationSlices: [RenderedAnnotationSlice] = []
        var isProgrammaticSelectionUpdate = false

        private weak var textView: ReaderParagraphUITextView?
        private var singleTapRecognizer: UITapGestureRecognizer?
        private var doubleTapRecognizer: UITapGestureRecognizer?
        private var pencilTapRecognizer: UITapGestureRecognizer?
        private var pencilPanRecognizer: UIPanGestureRecognizer?
        private var hoverRecognizer: UIHoverGestureRecognizer?

        private var activePencilStrokePoints: [CGPoint] = []
        private let strokeLayer = CAShapeLayer()
        private let hoverLayer = CAShapeLayer()

        init(parent: InteractiveParagraphTextView) {
            self.parent = parent
        }

        func attachGestures(to textView: ReaderParagraphUITextView) {
            self.textView = textView

            // Hover layer for Apple Pencil hover preview
            hoverLayer.fillColor = UIColor.systemYellow.withAlphaComponent(0.16).cgColor
            hoverLayer.strokeColor = UIColor.clear.cgColor
            textView.layer.insertSublayer(hoverLayer, at: 0)

            // Active Pencil stroke trail layer
            strokeLayer.fillColor = UIColor.clear.cgColor
            strokeLayer.lineCap = .round
            strokeLayer.lineJoin = .round
            strokeLayer.lineWidth = 14
            textView.layer.addSublayer(strokeLayer)

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleDirectTap(_:)))
            tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            tap.delegate = self
            textView.addGestureRecognizer(tap)
            self.singleTapRecognizer = tap

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDirectDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            doubleTap.delegate = self
            textView.addGestureRecognizer(doubleTap)
            self.doubleTapRecognizer = doubleTap

            let pencilTap = UITapGestureRecognizer(target: self, action: #selector(handlePencilTap(_:)))
            pencilTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            pencilTap.delegate = self
            textView.addGestureRecognizer(pencilTap)
            self.pencilTapRecognizer = pencilTap

            let pencilPan = UIPanGestureRecognizer(target: self, action: #selector(handlePencilPan(_:)))
            pencilPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            pencilPan.maximumNumberOfTouches = 1
            pencilPan.delegate = self
            textView.addGestureRecognizer(pencilPan)
            self.pencilPanRecognizer = pencilPan
            pencilTap.require(toFail: pencilPan)

            let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
            hover.delegate = self
            textView.addGestureRecognizer(hover)
            self.hoverRecognizer = hover

            updateGestureConfiguration()
        }

        func updateGestureConfiguration() {
            guard let singleTapRecognizer, let doubleTapRecognizer else { return }
            doubleTapRecognizer.isEnabled = parent.doubleTapToHighlight
            if parent.doubleTapToHighlight {
                singleTapRecognizer.require(toFail: doubleTapRecognizer)
            }
        }

        // MARK: - Gesture Handlers

        @objc private func handleDirectTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = textView else { return }
            if tv.selectedRange.length > 0 {
                tv.selectedRange = NSRange(location: 0, length: 0)
                return
            }
            let pt = recognizer.location(in: tv)
            guard let utf16Offset = utf16CharacterOffset(at: pt, in: tv) else { return }

            // Check if tap landed on an internal link (footnote / crossref)
            if utf16Offset < tv.attributedText.length,
               tv.attributedText.attribute(.link, at: utf16Offset, effectiveRange: nil) != nil {
                return
            }

            let anchorRect = rectForUTF16Range(NSRange(location: utf16Offset, length: 1), in: tv)

            // If tapped on an existing annotation, open its menu
            if let slice = annotationSlices.first(where: { NSLocationInRange(utf16Offset, $0.utf16Range) }) {
                parent.onTapExistingAnnotation?(slice.annotationID, anchorRect)
                return
            }

            if let pos = textPosition(atUTF16Offset: utf16Offset, isEnd: false) {
                parent.onTapSentence?(pos, anchorRect)
            }
        }

        @objc private func handleDirectDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, parent.doubleTapToHighlight, let tv = textView else { return }
            let pt = recognizer.location(in: tv)
            guard let utf16Offset = utf16CharacterOffset(at: pt, in: tv),
                  let pos = textPosition(atUTF16Offset: utf16Offset, isEnd: false) else {
                return
            }
            tv.selectedRange = NSRange(location: 0, length: 0)
            parent.onDoubleTapSentence?(pos)
        }

        @objc private func handlePencilTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let tv = textView else { return }
            let pt = recognizer.location(in: tv)
            guard let utf16Offset = utf16CharacterOffset(at: pt, in: tv),
                  let pos = textPosition(atUTF16Offset: utf16Offset, isEnd: false) else {
                return
            }
            parent.onPencilTapSentence?(pos)
        }

        @objc private func handlePencilPan(_ recognizer: UIPanGestureRecognizer) {
            guard let tv = textView else { return }
            let pt = recognizer.location(in: tv)

            switch recognizer.state {
            case .began:
                activePencilStrokePoints = [pt]
                strokeLayer.strokeColor = (parent.isPencilEraserActive
                    ? UIColor.systemRed.withAlphaComponent(0.28)
                    : UIColor.systemYellow.withAlphaComponent(0.38)).cgColor
                updateStrokePath()

            case .changed:
                activePencilStrokePoints.append(pt)
                updateStrokePath()

            case .ended:
                activePencilStrokePoints.append(pt)
                let offsets = activePencilStrokePoints.compactMap { utf16CharacterOffset(at: $0, in: tv) }
                activePencilStrokePoints.removeAll()
                strokeLayer.path = nil

                guard let minOff = offsets.min(), let maxOff = offsets.max() else { return }
                let lo = minOff
                let hi = max(minOff + 1, min(maxOff + 1, tv.attributedText.length))
                if let startPos = textPosition(atUTF16Offset: lo, isEnd: false),
                   let endPos = textPosition(atUTF16Offset: hi, isEnd: true) {
                    parent.onPencilStrokeRange?(startPos, endPos)
                }

            case .cancelled, .failed:
                activePencilStrokePoints.removeAll()
                strokeLayer.path = nil

            default:
                break
            }
        }

        @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
            guard let tv = textView else { return }
            switch recognizer.state {
            case .began, .changed:
                let pt = recognizer.location(in: tv)
                guard let offset = utf16CharacterOffset(at: pt, in: tv),
                      let range = lineOrSentenceUTF16Range(around: offset, in: tv) else {
                    hoverLayer.path = nil
                    return
                }
                let path = UIBezierPath()
                for rect in selectionRects(forUTF16Range: range, in: tv) {
                    path.append(UIBezierPath(roundedRect: rect, cornerRadius: 4))
                }
                hoverLayer.path = path.cgPath

            default:
                hoverLayer.path = nil
            }
        }

        private func updateStrokePath() {
            guard activePencilStrokePoints.count >= 2 else { return }
            let path = UIBezierPath()
            path.move(to: activePencilStrokePoints[0])
            for pt in activePencilStrokePoints.dropFirst() {
                path.addLine(to: pt)
            }
            strokeLayer.path = path.cgPath
        }

        // MARK: - UIGestureRecognizerDelegate

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            if gestureRecognizer == hoverRecognizer || otherGestureRecognizer == hoverRecognizer {
                return true
            }
            if gestureRecognizer == singleTapRecognizer || gestureRecognizer == doubleTapRecognizer {
                return true
            }
            return false
        }

        // MARK: - UITextViewDelegate (Atomic Math Selection, Edit Menu, Links)

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isProgrammaticSelectionUpdate else { return }
            let sel = textView.selectedRange
            guard sel.length > 0 else { return }

            var newLoc = sel.location
            var newEnd = NSMaxRange(sel)

            for entry in inlineEntries where entry.isMath {
                let mStart = entry.utf16Range.location
                let mEnd = NSMaxRange(entry.utf16Range)
                if newLoc < mEnd && newEnd > mStart {
                    newLoc = min(newLoc, mStart)
                    newEnd = max(newEnd, mEnd)
                }
            }

            let expanded = NSRange(location: newLoc, length: max(0, newEnd - newLoc))
            if expanded != sel {
                isProgrammaticSelectionUpdate = true
                textView.selectedRange = expanded
                isProgrammaticSelectionUpdate = false
            }
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            if case .link(let url) = textItem.content, url.scheme == "papervoice" {
                return UIAction { [weak self] _ in
                    _ = self?.parent.onHandleURL(url)
                }
            }
            return defaultAction
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard range.length > 0,
                  let startPos = textPosition(atUTF16Offset: range.location, isEnd: false),
                  let endPos = textPosition(atUTF16Offset: NSMaxRange(range), isEnd: true) else {
                return UIMenu(children: suggestedActions)
            }

            var customActions: [UIMenuElement] = []

            let quickHighlight = UIAction(
                title: "Highlight",
                image: UIImage(systemName: "highlighter")
            ) { [weak self] _ in
                self?.parent.onHighlightRange?(startPos, endPos, nil, false)
                textView.selectedRange = NSRange(location: 0, length: 0)
            }
            customActions.append(quickHighlight)

            let colorItems: [UIAction] = AnnotationColor.allCases.map { color in
                UIAction(
                    title: color.displayName,
                    image: UIImage(systemName: "circle.fill")?.withTintColor(color.uiColor, renderingMode: .alwaysOriginal)
                ) { [weak self] _ in
                    self?.parent.onHighlightRange?(startPos, endPos, .highlight(color), false)
                    textView.selectedRange = NSRange(location: 0, length: 0)
                }
            } + [
                UIAction(title: "Underline", image: UIImage(systemName: "underline")) { [weak self] _ in
                    self?.parent.onHighlightRange?(startPos, endPos, .underline(.blue), false)
                    textView.selectedRange = NSRange(location: 0, length: 0)
                }
            ]
            customActions.append(UIMenu(title: "Colors", image: UIImage(systemName: "paintpalette"), children: colorItems))

            let addNote = UIAction(
                title: "Add Note",
                image: UIImage(systemName: "square.and.pencil")
            ) { [weak self] _ in
                self?.parent.onHighlightRange?(startPos, endPos, nil, true)
                textView.selectedRange = NSRange(location: 0, length: 0)
            }
            customActions.append(addNote)

            // Copy as LaTeX when selection touches an inline math formula
            let touchedLatex = inlineEntries.compactMap { entry -> String? in
                guard entry.isMath,
                      let latex = entry.latex?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !latex.isEmpty else {
                    return nil
                }
                let mStart = entry.utf16Range.location
                let mEnd = NSMaxRange(entry.utf16Range)
                return (range.location < mEnd && NSMaxRange(range) > mStart) ? latex : nil
            }
            if !touchedLatex.isEmpty {
                let joinedLatex = touchedLatex.joined(separator: " ")
                let copyLatex = UIAction(
                    title: "Copy as LaTeX",
                    image: UIImage(systemName: "function")
                ) { [weak self] _ in
                    UIPasteboard.general.string = joinedLatex
                    self?.parent.onCopyLatex?(joinedLatex)
                }
                customActions.append(copyLatex)
            }

            return UIMenu(children: customActions + suggestedActions)
        }

        // MARK: - Coordinate Mapping Helpers

        private func utf16CharacterOffset(at point: CGPoint, in textView: UITextView) -> Int? {
            guard textView.attributedText.length > 0 else { return nil }
            let clampedX = max(0, min(point.x, textView.bounds.width - 1))
            let clampedY = max(0, min(point.y, textView.bounds.height - 1))
            guard let pos = textView.closestPosition(to: CGPoint(x: clampedX, y: clampedY)) else {
                return nil
            }
            let offset = textView.offset(from: textView.beginningOfDocument, to: pos)
            return max(0, min(offset, textView.attributedText.length - 1))
        }

        private func rectForUTF16Range(_ range: NSRange, in textView: UITextView) -> CGRect {
            let rects = selectionRects(forUTF16Range: range, in: textView)
            if let first = rects.first {
                return rects.dropFirst().reduce(first) { $0.union($1) }
            }
            return CGRect(x: textView.bounds.midX, y: textView.bounds.midY, width: 10, height: 20)
        }

        private func selectionRects(forUTF16Range range: NSRange, in textView: UITextView) -> [CGRect] {
            let safeLoc = max(0, min(range.location, textView.attributedText.length))
            let safeEnd = max(safeLoc, min(NSMaxRange(range), textView.attributedText.length))
            guard let start = textView.position(from: textView.beginningOfDocument, offset: safeLoc),
                  let end = textView.position(from: textView.beginningOfDocument, offset: safeEnd),
                  let textRange = textView.textRange(from: start, to: end) else {
                return []
            }
            return textView.selectionRects(for: textRange).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
        }

        private func lineOrSentenceUTF16Range(around utf16Offset: Int, in textView: UITextView) -> NSRange? {
            let str = textView.attributedText.string as NSString
            guard str.length > 0 else { return nil }
            let safeOffset = max(0, min(utf16Offset, str.length - 1))
            var foundRange = NSRange(location: safeOffset, length: 1)
            str.enumerateSubstrings(
                in: NSRange(location: 0, length: str.length),
                options: [.bySentences, .substringNotRequired]
            ) { _, substringRange, _, stop in
                if NSLocationInRange(safeOffset, substringRange) {
                    foundRange = substringRange
                    stop.pointee = true
                }
            }
            return foundRange
        }

        private func textPosition(atUTF16Offset utf16Offset: Int, isEnd: Bool) -> TextPosition? {
            guard !inlineEntries.isEmpty else { return nil }
            let totalUTF16 = inlineEntries.last.map { NSMaxRange($0.utf16Range) } ?? 0
            let clamped = max(0, min(utf16Offset, totalUTF16))

            let entry: InlineMappingEntry
            if isEnd && clamped > 0 {
                entry = inlineEntries.last(where: { clamped > $0.utf16Range.location && clamped <= NSMaxRange($0.utf16Range) })
                    ?? inlineEntries.last!
            } else {
                entry = inlineEntries.first(where: { clamped >= $0.utf16Range.location && clamped < NSMaxRange($0.utf16Range) })
                    ?? inlineEntries.last!
            }

            if entry.isMath {
                let offset = isEnd ? entry.displayCount : 0
                return TextPosition(
                    item: parent.itemIndex,
                    row: parent.rowIndex,
                    inline: entry.inlineIndex,
                    offset: offset
                )
            }

            let localUTF16 = max(0, min(clamped - entry.utf16Range.location, entry.utf16Range.length))
            let display = entry.inline.displayText
            let clampedUTF16 = min(localUTF16, display.utf16.count)
            let strIdx = String.Index(utf16Offset: clampedUTF16, in: display)
            let charOffset = display.distance(from: display.startIndex, to: strIdx)

            return TextPosition(
                item: parent.itemIndex,
                row: parent.rowIndex,
                inline: entry.inlineIndex,
                offset: max(0, min(charOffset, entry.displayCount))
            )
        }
    }
}

final class ReaderParagraphUITextView: UITextView {
    override var canBecomeFirstResponder: Bool { true }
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
