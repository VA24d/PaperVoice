import PDFKit
import SwiftUI

struct PDFPageSheet: View {
    let pdfURL: URL
    let initialPageIndex: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PDFKitView(pdfURL: pdfURL, pageIndex: initialPageIndex)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Original Page \(initialPageIndex + 1)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct PDFKitView: UIViewRepresentable {
    let pdfURL: URL
    let pageIndex: Int

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        if let doc = PDFDocument(url: pdfURL) {
            view.document = doc
            let clamped = max(0, min(pageIndex, doc.pageCount - 1))
            if let page = doc.page(at: clamped) {
                view.go(to: page)
            }
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != pdfURL, let doc = PDFDocument(url: pdfURL) {
            uiView.document = doc
        }
        if let doc = uiView.document, doc.pageCount > 0 {
            let clamped = max(0, min(pageIndex, doc.pageCount - 1))
            if let page = doc.page(at: clamped), uiView.currentPage != page {
                uiView.go(to: page)
            }
        }
    }
}
