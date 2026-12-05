import Foundation
import PDFKit

/// Extracts bare arXiv identifiers (without version suffixes) from PDF filenames, metadata, or page-1 text.
enum ArxivIDDetector {
    /// Strips a trailing version suffix (e.g., `2504.04699v2` -> `2504.04699`).
    static func stripVersion(_ rawID: String) -> String {
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"v\d+$"#, options: .regularExpression) else {
            return trimmed
        }
        return String(trimmed[..<range.lowerBound])
    }

    /// Detects an arXiv ID from a PDF URL's filename, PDF metadata, or page-1 text.
    static func detect(pdfURL: URL) -> String? {
        if let fromFilename = extractFromFilename(pdfURL.deletingPathExtension().lastPathComponent) {
            return fromFilename
        }

        guard let document = PDFDocument(url: pdfURL) else {
            return nil
        }

        if let attributes = document.documentAttributes,
           let fromMetadata = extractFromMetadata(attributes) {
            return fromMetadata
        }

        if document.pageCount > 0,
           let pageText = document.page(at: 0)?.string,
           let fromPage = extractFromText(pageText) {
            return fromPage
        }

        return nil
    }

    /// Extracts an arXiv ID from a filename stem such as `10_R2Vul_RLAIF_Distillation_2504.04699`.
    static func extractFromFilename(_ filename: String) -> String? {
        // Explicit `arXiv:` or `arxiv_` prefix first (covers both modern and old-style IDs).
        if let explicit = extractFromText(filename) {
            return explicit
        }
        // Bare modern ID in filename: YYMM.NNNN(N)[vN], bounded by non-digits, YY >= 07, MM in 01...12.
        let pattern = #"(?<![0-9])((?:0[7-9]|[1-9][0-9])(?:0[1-9]|1[0-2])\.\d{4,5})(?:v\d+)?(?![0-9])"#
        return firstCapture(in: filename, pattern: pattern)
    }

    /// Extracts an arXiv ID from PDF document attributes (DOI, arXivID, Subject, Keywords, etc.).
    static func extractFromMetadata(_ attributes: [AnyHashable: Any]) -> String? {
        for (key, value) in attributes {
            let keyString = String(describing: key).lowercased()
            let text = String(describing: value)
            if let explicit = extractFromText(text) {
                return explicit
            }
            if keyString.contains("arxiv"),
               let bare = firstCapture(in: text, pattern: #"(\d{4}\.\d{4,5})(?:v\d+)?"#) {
                return bare
            }
        }
        return nil
    }

    /// Extracts an arXiv ID from page text or URLs (`arXiv:2504.04699v2`, `arxiv.org/abs/...`, `10.48550/arXiv....`).
    static func extractFromText(_ text: String) -> String? {
        let patterns = [
            // Modern ID with explicit prefix: arXiv:2504.04699v2 or arXiv:2504.04699
            #"(?i)\barXiv\s*[:/_-]?\s*(\d{4}\.\d{4,5})(?:v\d+)?\b"#,
            // arXiv URL or DOI
            #"(?i)(?:arxiv\.org/(?:abs|pdf|html)/|10\.48550/arXiv\.)(\d{4}\.\d{4,5})(?:v\d+)?"#,
            // Legacy archive/YYMMNNN format with explicit arXiv prefix
            #"(?i)\barXiv\s*[:]\s*([a-z-]+(?:\.[A-Z]{2})?/\d{7})(?:v\d+)?\b"#
        ]
        for pattern in patterns {
            if let match = firstCapture(in: text, pattern: pattern) {
                return stripVersion(match)
            }
        }
        return nil
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return stripVersion(String(text[captureRange]))
    }
}
