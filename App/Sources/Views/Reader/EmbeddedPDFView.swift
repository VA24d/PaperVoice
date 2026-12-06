import PDFKit
import SwiftUI
import UIKit

/// Where the PDF pane should be, and which sentence to mark, while audio plays.
struct PDFFollowTarget: Equatable {
    var page: Int
    /// Spoken sentence text, used to find and mark the sentence on the page.
    var sentence: String?
    /// False while the user has scrolled away on their own: the mark updates but the view stays put.
    var mayScroll: Bool
    /// Bumped by "Jump to Current" so an unchanged target still re-applies.
    var nonce: Int
}

/// PDFView whose internal scroll view gets explicit insets: the real safe area (toolbar on top, tab bar
/// and mini player accessory at the bottom) plus a little air, so the first and last lines of a page can
/// scroll clear of the overlays. Works in full-screen too, where the safe area shrinks.
final class InsetPDFView: PDFView {
    private var lastApplied: UIEdgeInsets = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let scroll = Self.findScrollView(in: self) else { return }
        let safe = safeAreaInsets
        let insets = UIEdgeInsets(top: safe.top + 8, left: 0, bottom: safe.bottom + 24, right: 0)
        scroll.contentInsetAdjustmentBehavior = .never
        guard insets != lastApplied else { return }
        let atTop = scroll.contentOffset.y <= -lastApplied.top + 1
        lastApplied = insets
        scroll.contentInset = insets
        scroll.verticalScrollIndicatorInsets = UIEdgeInsets(top: safe.top, left: 0, bottom: safe.bottom, right: 0)
        if atTop { scroll.contentOffset.y = -insets.top }
    }

    private static func findScrollView(in view: UIView) -> UIScrollView? {
        for sub in view.subviews {
            if let s = sub as? UIScrollView { return s }
            if let s = findScrollView(in: sub) { return s }
        }
        return nil
    }
}

/// The original PDF shown in place of the reader content (no sheet).
struct EmbeddedPDFView: UIViewRepresentable {
    let url: URL
    let initialPage: Int
    let follow: PDFFollowTarget?
    let onPageChange: (Int) -> Void
    let onUserScroll: () -> Void
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> InsetPDFView {
        let view = InsetPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .secondarySystemBackground
        view.document = PDFDocument(url: url)
        if let doc = view.document, doc.pageCount > 0,
           let page = doc.page(at: max(0, min(initialPage, doc.pageCount - 1))) {
            view.go(to: page)
        }
        let c = context.coordinator
        c.pdfView = view
        NotificationCenter.default.addObserver(
            c, selector: #selector(Coordinator.pageChanged), name: .PDFViewPageChanged, object: view
        )
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped))
        tap.cancelsTouchesInView = false
        tap.delegate = c
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.panned(_:)))
        pan.cancelsTouchesInView = false
        pan.delegate = c
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ view: InsetPDFView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard follow != c.lastFollow else { return }
        let previous = c.lastFollow
        c.lastFollow = follow
        c.apply(follow, previous: previous)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: EmbeddedPDFView
        weak var pdfView: PDFView?
        var lastFollow: PDFFollowTarget?

        init(_ parent: EmbeddedPDFView) { self.parent = parent }

        @objc func pageChanged() {
            guard let view = pdfView, let doc = view.document, let page = view.currentPage else { return }
            let idx = doc.index(for: page)
            if idx != NSNotFound { parent.onPageChange(idx) }
        }

        @objc func tapped() { parent.onTap() }

        @objc func panned(_ g: UIPanGestureRecognizer) {
            if g.state == .began { parent.onUserScroll() }
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        func apply(_ target: PDFFollowTarget?, previous: PDFFollowTarget?) {
            guard let view = pdfView, let doc = view.document else { return }
            guard let target else {
                view.highlightedSelections = nil
                return
            }
            let pageIndex = max(0, min(target.page, doc.pageCount - 1))
            guard let page = doc.page(at: pageIndex) else { return }

            if let selection = Self.selection(for: target.sentence, on: page) {
                selection.color = UIColor.systemYellow.withAlphaComponent(0.45)
                view.highlightedSelections = [selection]
                if target.mayScroll {
                    let rect = selection.bounds(for: page)
                    let inView = view.convert(rect, from: page)
                    if !view.bounds.inset(by: UIEdgeInsets(top: view.safeAreaInsets.top + 60, left: 0, bottom: view.safeAreaInsets.bottom + 80, right: 0)).contains(inView) {
                        view.go(to: CGRect(x: rect.minX, y: rect.maxY + 80, width: rect.width, height: 1), on: page)
                    }
                }
            } else {
                view.highlightedSelections = nil
                if target.mayScroll, view.currentPage != page { view.go(to: page) }
            }
        }

        /// Marks the sentence by matching its first and last words in the page text.
        static func selection(for sentence: String?, on page: PDFPage) -> PDFSelection? {
            guard let sentence, let text = page.string else { return nil }
            let words = sentence.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard words.count >= 2 else { return nil }
            let ns = text as NSString
            for n in [8, 5, 3] where words.count >= n {
                guard let start = match(Array(words.prefix(n)), in: ns, from: 0) else { continue }
                var range = start
                if words.count > n,
                   let end = match(Array(words.suffix(min(n, 4))), in: ns, from: start.location + start.length),
                   end.location + end.length - start.location < 1600 {
                    range = NSRange(location: start.location, length: end.location + end.length - start.location)
                }
                return page.selection(for: range)
            }
            return nil
        }

        private static func match(_ words: [String], in text: NSString, from: Int) -> NSRange? {
            let pattern = words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "\\s+")
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            let r = re.firstMatch(in: text as String, range: NSRange(location: from, length: text.length - from))?.range
            return r
        }
    }
}
