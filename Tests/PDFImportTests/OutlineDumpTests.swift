import Foundation
import PDFKit
import PaperModel
import Testing
@testable import PDFImport

/// Debug harness: set PV_DUMP_PDFS to a ":"-separated list of PDFs and PV_DUMP_OUT to a directory.
/// Writes one text outline per PDF (headings with level, role, page, plus block counts).
@Suite("Outline dump (env gated)")
struct OutlineDumpTests {
    @Test("dump outlines", .enabled(if: ProcessInfo.processInfo.environment["PV_DUMP_PDFS"] != nil))
    func dump() async throws {
        let env = ProcessInfo.processInfo.environment
        let outDir = URL(fileURLWithPath: env["PV_DUMP_OUT"] ?? NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        for path in env["PV_DUMP_PDFS"]!.split(separator: ":").map(String.init) {
            let url = URL(fileURLWithPath: path)
            let assets = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let paper = try await PDFImporter().importPaper(pdfURL: url, assetsDir: assets)
            var out = "TITLE: \(paper.title)\nBLOCKS: \(paper.blocks.count)\n"
            for b in paper.blocks {
                let p = b.pageIndex ?? -1
                switch b.kind {
                case .heading(let l, let n, let t): out += "H\(l) p\(p) \(b.role) [\(n ?? "")] \(t)\n"
                case .paragraph(let inl):
                    out += "P p\(p) \(b.role) \(Self.plain(inl))\n"
                case .list(_, let items): out += "L p\(p) \(items.count) items\n"
                default: out += "O p\(p)\n"
                }
            }
            let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: " ", with: "_")
            try out.write(to: outDir.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        }
    }
    static func plain(_ inl: [Inline]) -> String {
        inl.map { i -> String in
            switch i {
            case .text(let s, _): return s
            case .math(_, let f): return f
            case .citation(let d, _): return d
            case .crossRef(let d, _): return d
            default: return ""
            }
        }.joined()
    }
}

@Suite("Font histogram (env gated)")
struct FontHistogramTests {
    @Test("histogram", .enabled(if: ProcessInfo.processInfo.environment["PV_HIST_PDF"] != nil))
    func hist() throws {
        import_()
    }
    func import_() {
        let path = ProcessInfo.processInfo.environment["PV_HIST_PDF"]!
        guard let doc = PDFDocument(url: URL(fileURLWithPath: path)) else { return }
        let (pages, body) = TextExtractor.extractDocument(doc)
        var h: [CGFloat: Int] = [:]
        for p in pages { for l in p.lines { h[(l.fontSize * 2).rounded() / 2, default: 0] += 1 } }
        var out = "body=\(body)\n"
        for (k, v) in h.sorted(by: { $0.key < $1.key }) { out += "\(k): \(v)\n" }
        try? out.write(toFile: ProcessInfo.processInfo.environment["PV_DUMP_OUT"]! + "/hist.txt", atomically: true, encoding: .utf8)
    }
}
