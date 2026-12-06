import Foundation

/// What a pasted string refers to, before any network call.
public enum LinkTarget: Equatable, Sendable {
    case arxiv(id: String)
    case acm(doi: String)
    case ieee(document: String)
    case doi(String)
    case file(URL)
    case webpage(URL)
}

public enum LinkImportError: Error, Equatable, Sendable {
    case notAPaper
    case notFound
    case paywalled(publisherURL: URL?)
    case offline
    case tooLarge
    case network(String)
}

extension LinkImportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notAPaper: "That doesn't look like a paper link."
        case .notFound: "Nothing found at that link."
        case .paywalled: "No free copy found."
        case .offline: "You're offline."
        case .tooLarge: "That file is too large (200 MB limit)."
        case .network(let m): "Download failed: \(m)"
        }
    }
}

public enum LinkClassifier {
    /// Classifies pasted text. Returns nil for junk.
    public static func classify(_ raw: String) -> LinkTarget? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < 2048, !text.contains("\n") else { return nil }

        if let id = bareArxivID(text) { return .arxiv(id: id) }

        if let doi = bareDOI(text) { return fromDOI(doi) }

        var candidate = text
        if !candidate.lowercased().hasPrefix("http"), candidate.contains("."), !candidate.contains(" "),
           candidate.range(of: #"^[A-Za-z0-9.-]+\.[A-Za-z]{2,}(/|$)"#, options: .regularExpression) != nil {
            candidate = "https://" + candidate
        }
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host?.lowercased() else { return nil }
        let path = url.path

        if host == "arxiv.org" || host.hasSuffix(".arxiv.org") || host == "alphaxiv.org" || host.hasSuffix(".alphaxiv.org")
            || host == "ar5iv.org" || host == "ar5iv.labs.arxiv.org" {
            if let id = arxivID(inPath: path) { return .arxiv(id: id) }
            return nil
        }
        if host == "doi.org" || host == "dx.doi.org" {
            let doi = String(path.dropFirst()).removingPercentEncoding ?? String(path.dropFirst())
            return doi.hasPrefix("10.") ? fromDOI(cleanDOI(doi)) : nil
        }
        if host == "dl.acm.org" {
            if let r = path.range(of: #"/doi/(?:abs/|full/|pdf/|epdf/|fullHtml/|book/)?(10\.\d{4,9}/.+)$"#, options: .regularExpression) {
                let tail = String(path[r])
                if let d = tail.range(of: "10.") {
                    return .acm(doi: cleanDOI(String(tail[d.lowerBound...])))
                }
            }
            return nil
        }
        if host == "ieeexplore.ieee.org" {
            if let m = firstCapture(in: path, pattern: #"/(?:document|abstract/document|xpl/articleDetails)/(\d{5,9})"#) {
                return .ieee(document: m)
            }
            if let m = firstCapture(in: url.absoluteString, pattern: #"arnumber=(\d{5,9})"#) {
                return .ieee(document: m)
            }
            return nil
        }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" || ext == "epub" { return .file(url) }
        if path.count <= 1 && url.query == nil { return nil }  // bare home page
        return .webpage(url)
    }

    static func fromDOI(_ doi: String) -> LinkTarget {
        if doi.hasPrefix("10.1145/") { return .acm(doi: doi) }
        if let id = firstCapture(in: doi, pattern: #"^10\.48550/arxiv\.(.+)$"#, options: .caseInsensitive) { return .arxiv(id: id) }
        return .doi(doi)
    }

    static func cleanDOI(_ s: String) -> String {
        var d = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,;)\"'"))
        if let q = d.firstIndex(where: { $0 == "?" || $0 == "#" }) { d = String(d[..<q]) }
        return d
    }

    static func bareDOI(_ text: String) -> String? {
        var t = text
        for prefix in ["doi:", "DOI:", "doi ", "DOI "] where t.hasPrefix(prefix) { t = String(t.dropFirst(prefix.count)); break }
        t = t.trimmingCharacters(in: .whitespaces)
        guard t.range(of: #"^10\.\d{4,9}/\S+$"#, options: .regularExpression) != nil else { return nil }
        return cleanDOI(t)
    }

    static func bareArxivID(_ text: String) -> String? {
        var t = text
        if t.lowercased().hasPrefix("arxiv:") { t = String(t.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        if t.range(of: #"^(?:(?:0[7-9]|1[0-4])(?:0[1-9]|1[0-2])\.\d{4}|(?:1[5-9]|[2-9]\d)(?:0[1-9]|1[0-2])\.\d{5})(v\d+)?$"#, options: .regularExpression) != nil
            || t.range(of: #"^[a-z\-]+(\.[A-Z]{2})?/\d{7}(v\d+)?$"#, options: .regularExpression) != nil {
            return stripVersion(t)
        }
        return nil
    }

    static func arxivID(inPath path: String) -> String? {
        let p = path.hasSuffix(".pdf") ? String(path.dropLast(4)) : path
        if let m = firstCapture(in: p, pattern: #"/(?:abs|pdf|html|v\d+)/(\d{4}\.\d{4,5})(?:v\d+)?"#)
            ?? firstCapture(in: p, pattern: #"/(?:abs|pdf|html)/([a-z\-]+(?:\.[A-Z]{2})?/\d{7})(?:v\d+)?"#)
            ?? firstCapture(in: p, pattern: #"^/(\d{4}\.\d{4,5})(?:v\d+)?/?$"#) {
            return m
        }
        return nil
    }

    static func stripVersion(_ s: String) -> String {
        guard let r = s.range(of: #"v\d+$"#, options: .regularExpression) else { return s }
        return String(s[..<r.lowerBound])
    }

    static func firstCapture(in s: String, pattern: String, options: NSRegularExpression.Options = []) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }
}
