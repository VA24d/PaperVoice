import Annotations
import PaperModel
import PDFKit
import PencilKit
import SwiftUI
import UIKit

struct PDFPageSheet: View {
    let pdfURL: URL
    let initialPageIndex: Int
    var annotatedPDFURL: URL? = nil
    var inkSidecarURL: URL? = nil
    var paper: Paper? = nil
    var annotations: [Annotation] = []

    @Environment(\.dismiss) private var dismiss

    @State private var isInkMode: Bool = false
    @State private var pencilOnly: Bool = false
    @State private var saveStatusMessage: String?

    var body: some View {
        NavigationStack {
            AnnotatedPDFKitView(
                originalPDFURL: pdfURL,
                annotatedPDFURL: annotatedPDFURL,
                inkSidecarURL: inkSidecarURL,
                paper: paper,
                annotations: annotations,
                pageIndex: initialPageIndex,
                isInkMode: isInkMode,
                pencilOnly: pencilOnly,
                onSaved: {
                    saveStatusMessage = "Saved"
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        saveStatusMessage = nil
                    }
                }
            )
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Original Page \(initialPageIndex + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    if annotatedPDFURL != nil {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                isInkMode.toggle()
                            }
                        } label: {
                            Label(
                                isInkMode ? "Finish Ink" : "Annotate PDF",
                                systemImage: isInkMode ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle"
                            )
                        }
                        .tint(isInkMode ? .accentColor : .primary)
                        .accessibilityLabel(isInkMode ? "Exit PDF ink mode" : "Annotate PDF with ink")

                        if isInkMode {
                            Toggle("Pencil Only", isOn: $pencilOnly)
                                .toggleStyle(.button)
                                .font(.caption)
                        }
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let saveStatusMessage {
                        Text(saveStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct AnnotatedPDFKitView: UIViewRepresentable {
    let originalPDFURL: URL
    let annotatedPDFURL: URL?
    let inkSidecarURL: URL?
    let paper: Paper?
    let annotations: [Annotation]
    let pageIndex: Int
    let isInkMode: Bool
    let pencilOnly: Bool
    let onSaved: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.pageOverlayViewProvider = context.coordinator

        let sourceURL: URL = {
            if let annotatedPDFURL, FileManager.default.fileExists(atPath: annotatedPDFURL.path) {
                return annotatedPDFURL
            }
            return originalPDFURL
        }()

        context.coordinator.loadSidecarDrawings()
        if let doc = PDFDocument(url: sourceURL) {
            context.coordinator.mirrorReaderHighlights(onto: doc)
            view.document = doc
            let clamped = max(0, min(pageIndex, doc.pageCount - 1))
            if let page = doc.page(at: clamped) {
                view.go(to: page)
            }
        }
        view.isInMarkupMode = isInkMode
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        context.coordinator.parent = self
        uiView.isInMarkupMode = isInkMode
        context.coordinator.updateOverlayMode(
            isInkMode: isInkMode,
            pencilOnly: pencilOnly,
            currentPage: uiView.currentPage
        )
    }

    // MARK: - Coordinator (PDFPageOverlayViewProvider + PKCanvasViewDelegate)

    @MainActor
    final class Coordinator: NSObject, @preconcurrency PDFPageOverlayViewProvider, PKCanvasViewDelegate {
        var parent: AnnotatedPDFKitView
        private var canvasByPageIndex: [Int: PKCanvasView] = [:]
        private var drawingsByPageIndex: [Int: PKDrawing] = [:]
        private var pageIndexByCanvas: [ObjectIdentifier: Int] = [:]
        private var toolPicker = PKToolPicker()
        private var isRestoringCanvas = false

        init(parent: AnnotatedPDFKitView) {
            self.parent = parent
        }

        // MARK: PDFPageOverlayViewProvider

        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            guard let doc = view.document else { return nil }
            let idx = doc.index(for: page)
            guard idx != NSNotFound else { return nil }

            if let existing = canvasByPageIndex[idx] {
                return existing
            }

            let canvas = PKCanvasView()
            canvas.backgroundColor = .clear
            canvas.isOpaque = false
            canvas.delegate = self
            canvas.drawingPolicy = parent.pencilOnly ? .pencilOnly : .anyInput
            canvas.isUserInteractionEnabled = parent.isInkMode

            if let savedDrawing = drawingsByPageIndex[idx] {
                isRestoringCanvas = true
                canvas.drawing = savedDrawing
                isRestoringCanvas = false
            }

            toolPicker.addObserver(canvas)
            if parent.isInkMode {
                toolPicker.setVisible(true, forFirstResponder: canvas)
            }

            canvasByPageIndex[idx] = canvas
            pageIndexByCanvas[ObjectIdentifier(canvas)] = idx
            return canvas
        }

        func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            guard let canvas = overlayView as? PKCanvasView,
                  let idx = pageIndexByCanvas[ObjectIdentifier(canvas)] else {
                return
            }
            drawingsByPageIndex[idx] = canvas.drawing
        }

        func updateOverlayMode(isInkMode: Bool, pencilOnly: Bool, currentPage: PDFPage?) {
            let policy: PKCanvasViewDrawingPolicy = pencilOnly ? .pencilOnly : .anyInput
            for canvas in canvasByPageIndex.values {
                canvas.isUserInteractionEnabled = isInkMode
                if canvas.drawingPolicy != policy {
                    canvas.drawingPolicy = policy
                }
            }
            if isInkMode {
                if let page = currentPage,
                   let doc = page.document,
                   let canvas = canvasByPageIndex[doc.index(for: page)] {
                    toolPicker.setVisible(true, forFirstResponder: canvas)
                    canvas.becomeFirstResponder()
                } else if let first = canvasByPageIndex.values.first {
                    toolPicker.setVisible(true, forFirstResponder: first)
                    first.becomeFirstResponder()
                }
            } else {
                for canvas in canvasByPageIndex.values {
                    toolPicker.setVisible(false, forFirstResponder: canvas)
                    if canvas.isFirstResponder {
                        canvas.resignFirstResponder()
                    }
                }
            }
        }

        // MARK: PKCanvasViewDelegate

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isRestoringCanvas,
                  let idx = pageIndexByCanvas[ObjectIdentifier(canvasView)] else {
                return
            }
            drawingsByPageIndex[idx] = canvasView.drawing
            persistAnnotatedPDF(pageIndex: idx, canvas: canvasView)
        }

        // MARK: Persistence (annotated.pdf + sidecar drawings)

        func loadSidecarDrawings() {
            guard let sidecarURL = parent.inkSidecarURL,
                  let data = try? Data(contentsOf: sidecarURL),
                  let decoded = try? JSONDecoder().decode([Int: Data].self, from: data) else {
                return
            }
            for (idx, drawingData) in decoded {
                if let drawing = try? PKDrawing(data: drawingData) {
                    drawingsByPageIndex[idx] = drawing
                }
            }
        }

        private func persistAnnotatedPDF(pageIndex: Int, canvas: PKCanvasView) {
            guard let annotatedURL = parent.annotatedPDFURL else { return }

            // 1. Save lossless PKDrawing sidecar so strokes remain editable on re-open
            if let sidecarURL = parent.inkSidecarURL {
                var encoded: [Int: Data] = [:]
                for (idx, drawing) in drawingsByPageIndex where !drawing.bounds.isEmpty {
                    encoded[idx] = drawing.dataRepresentation()
                }
                if let data = try? JSONEncoder().encode(encoded) {
                    try? FileManager.default.createDirectory(at: sidecarURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: sidecarURL, options: .atomic)
                }
            }

            // 2. Write standard PDF .ink annotations + mirrored reader highlights into annotated.pdf
            let sourceURL = FileManager.default.fileExists(atPath: annotatedURL.path) ? annotatedURL : parent.originalPDFURL
            guard let doc = PDFDocument(url: sourceURL) else { return }
            mirrorReaderHighlights(onto: doc)

            if let page = doc.page(at: pageIndex) {
                let inkTag = "PaperVoiceInk:\(pageIndex)"
                for existing in page.annotations where existing.userName == inkTag {
                    page.removeAnnotation(existing)
                }

                let drawing = canvas.drawing
                let canvasBounds = canvas.bounds
                if !drawing.bounds.isEmpty && canvasBounds.width > 0 && canvasBounds.height > 0 {
                    let pageBounds = page.bounds(for: .mediaBox)
                    let scaleX = pageBounds.width / canvasBounds.width
                    let scaleY = pageBounds.height / canvasBounds.height

                    for stroke in drawing.strokes {
                        let path = UIBezierPath()
                        var first = true
                        for point in stroke.path {
                            let pdfPt = CGPoint(
                                x: pageBounds.minX + point.location.x * scaleX,
                                y: pageBounds.maxY - point.location.y * scaleY
                            )
                            if first {
                                path.move(to: pdfPt)
                                first = false
                            } else {
                                path.addLine(to: pdfPt)
                            }
                        }
                        let pdfBounds = path.bounds.insetBy(dx: -4, dy: -4)
                        let inkAnnot = PDFAnnotation(bounds: pdfBounds, forType: .ink, withProperties: nil)
                        inkAnnot.color = stroke.ink.color
                        inkAnnot.userName = inkTag
                        let border = PDFBorder()
                        border.lineWidth = max(1.5, (stroke.path.first?.size.width ?? 3) * scaleX)
                        inkAnnot.border = border
                        inkAnnot.add(path)
                        page.addAnnotation(inkAnnot)
                    }
                }
            }

            try? FileManager.default.createDirectory(at: annotatedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tempURL = annotatedURL.deletingLastPathComponent().appendingPathComponent("annotated.tmp.pdf")
            if doc.write(to: tempURL) {
                try? FileManager.default.removeItem(at: annotatedURL)
                try? FileManager.default.moveItem(at: tempURL, to: annotatedURL)
                parent.onSaved()
            }
        }

        // MARK: Mirror Reader Highlights onto Original PDF

        func mirrorReaderHighlights(onto doc: PDFDocument) {
            guard !parent.annotations.isEmpty else { return }

            let mirrorPrefix = "PaperVoiceMirror:"
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i) else { continue }
                for existing in page.annotations where existing.userName?.hasPrefix(mirrorPrefix) == true {
                    page.removeAnnotation(existing)
                }
            }

            let blockPageByID: [String: Int] = {
                guard let paper = parent.paper else { return [:] }
                var map: [String: Int] = [:]
                for block in paper.blocks {
                    if let p = block.pageIndex { map[block.id] = p }
                }
                return map
            }()

            for item in parent.annotations {
                let rawQuote = item.anchor.textQuote.exact
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard rawQuote.count >= 4 else { continue }

                // Search with a short clean substring if quote is multi-line/very long
                let searchQuery = rawQuote.count > 72 ? String(rawQuote.prefix(72)) : rawQuote
                let matches = doc.findString(searchQuery, withOptions: [.caseInsensitive])
                let preferredPageIdx = blockPageByID[item.anchor.start.blockID]

                let chosenSelection: PDFSelection? = {
                    if let preferredPageIdx,
                       let onPage = matches.first(where: { sel in
                           sel.pages.contains { doc.index(for: $0) == preferredPageIdx }
                       }) {
                        return onPage
                    }
                    return matches.first
                }()

                guard let chosenSelection else { continue }
                let subtype: PDFAnnotationSubtype = item.kind.isUnderline ? .underline : .highlight
                let color = item.kind.color.uiColor.withAlphaComponent(item.kind.isUnderline ? 0.9 : 0.32)

                for lineSel in chosenSelection.selectionsByLine() {
                    for page in lineSel.pages {
                        let bounds = lineSel.bounds(for: page)
                        guard !bounds.isEmpty else { continue }
                        let annot = PDFAnnotation(bounds: bounds, forType: subtype, withProperties: nil)
                        annot.color = color
                        annot.userName = "\(mirrorPrefix)\(item.id.uuidString)"
                        page.addAnnotation(annot)
                    }
                }
            }
        }
    }
}
