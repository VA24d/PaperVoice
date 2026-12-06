import Foundation

/// A place a PDF/EPUB might be downloaded from, in preference order.
public struct DownloadCandidate: Equatable, Sendable {
    public var url: URL
    public var name: String
    public init(url: URL, name: String) { self.url = url; self.name = name }
}

public struct LinkResolution: Equatable, Sendable {
    public var candidates: [DownloadCandidate]
    public var publisherURL: URL?
    public var title: String?
}

/// Turns a classified target into ordered download candidates. Network goes through the injected session.
public struct LinkResolver: Sendable {
    public static let userAgent = "PaperVoice/1.0 (iOS paper reader)"
    let session: URLSession
    let mailto: String?
    let openAlexBase: URL

    public init(session: URLSession = .shared, mailto: String? = nil,
                openAlexBase: URL = URL(string: "https://api.openalex.org")!) {
        self.session = session
        self.mailto = mailto
        self.openAlexBase = openAlexBase
    }

    public func resolve(_ target: LinkTarget) async throws -> LinkResolution {
        switch target {
        case .arxiv(let id):
            return LinkResolution(candidates: [Self.arxivCandidate(id)],
                                  publisherURL: URL(string: "https://arxiv.org/abs/\(id)"), title: nil)
        case .file(let url):
            let name = url.deletingPathExtension().lastPathComponent
            return LinkResolution(candidates: [DownloadCandidate(url: url, name: name)], publisherURL: url, title: nil)
        case .acm(let doi):
            let direct = DownloadCandidate(url: URL(string: "https://dl.acm.org/doi/pdf/\(doi)")!, name: Self.doiName(doi))
            let publisher = URL(string: "https://dl.acm.org/doi/\(doi)")
            var res = LinkResolution(candidates: [], publisherURL: publisher, title: nil)
            if let alex = try? await openAlex(doi: doi) {
                res = LinkResolution(candidates: alex.candidates, publisherURL: publisher, title: alex.title)
            }
            // arXiv copy first (better import), then ACM's open copy, then other OA copies.
            let arxiv = res.candidates.filter { $0.url.host?.contains("arxiv.org") == true }
            let rest = res.candidates.filter { $0.url.host?.contains("arxiv.org") != true }
            res.candidates = arxiv + [direct] + rest
            return res
        case .doi(let doi):
            let publisher = URL(string: "https://doi.org/\(doi)")
            let alex = try await openAlex(doi: doi)
            return LinkResolution(candidates: alex.candidates, publisherURL: publisher, title: alex.title)
        case .ieee(let doc):
            let page = URL(string: "https://ieeexplore.ieee.org/document/\(doc)")!
            // OpenAlex rarely indexes IEEE document numbers; no match means "no open copy found".
            let alex = (try? await openAlex(landingPage: page)) ?? AlexResult(candidates: [], title: nil)
            return LinkResolution(candidates: alex.candidates, publisherURL: page, title: alex.title)
        case .webpage(let url):
            return try await resolveWebpage(url)
        }
    }

    static func arxivCandidate(_ id: String) -> DownloadCandidate {
        DownloadCandidate(url: URL(string: "https://arxiv.org/pdf/\(id)")!, name: "arXiv-" + id.replacingOccurrences(of: "/", with: "_"))
    }

    static func doiName(_ doi: String) -> String {
        doi.replacingOccurrences(of: "/", with: "_")
    }

    // MARK: OpenAlex

    struct AlexResult { var candidates: [DownloadCandidate]; var title: String? }

    func openAlex(doi: String) async throws -> AlexResult {
        let escaped = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi
        return try await fetchAlex(path: "/works/doi:\(escaped)", query: [])
    }

    func openAlex(landingPage: URL) async throws -> AlexResult {
        let r = try await fetchAlexList(query: [URLQueryItem(name: "filter", value: "locations.landing_page_url:\(landingPage.absoluteString)"),
                                                URLQueryItem(name: "per-page", value: "1")])
        return r
    }

    func openAlex(title: String) async throws -> AlexResult {
        try await fetchAlexList(query: [URLQueryItem(name: "search", value: title), URLQueryItem(name: "per-page", value: "1")])
    }

    private func alexURL(path: String, query: [URLQueryItem]) -> URL {
        var comps = URLComponents(url: openAlexBase, resolvingAgainstBaseURL: false)!
        comps.percentEncodedPath = path
        var items = query
        if let mailto, !mailto.isEmpty { items.append(URLQueryItem(name: "mailto", value: mailto)) }
        comps.queryItems = items.isEmpty ? nil : items
        return comps.url!
    }

    private func fetchAlex(path: String, query: [URLQueryItem]) async throws -> AlexResult {
        let data = try await get(alexURL(path: path, query: query), accept: "application/json")
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LinkImportError.notFound }
        return Self.parseWork(obj)
    }

    private func fetchAlexList(query: [URLQueryItem]) async throws -> AlexResult {
        let data = try await get(alexURL(path: "/works", query: query), accept: "application/json")
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]], let first = results.first else { throw LinkImportError.notFound }
        return Self.parseWork(first)
    }

    /// Orders: arXiv location, best OA PDF, other OA PDFs. Empty list means no open copy.
    static func parseWork(_ work: [String: Any]) -> AlexResult {
        let title = work["title"] as? String ?? work["display_name"] as? String
        var locations: [[String: Any]] = []
        if let b = work["best_oa_location"] as? [String: Any] { locations.append(b) }
        if let p = work["primary_location"] as? [String: Any] { locations.append(p) }
        locations += (work["locations"] as? [[String: Any]]) ?? []

        var arxiv: [DownloadCandidate] = []
        var pdfs: [DownloadCandidate] = []
        var seen = Set<String>()
        let baseName = nameFor(title: title, work: work)
        for loc in locations {
            let landing = loc["landing_page_url"] as? String
            let pdf = loc["pdf_url"] as? String
            if let landing, let id = LinkClassifier.arxivID(inPath: URL(string: landing)?.path ?? ""),
               URL(string: landing)?.host?.contains("arxiv.org") == true, seen.insert("arxiv:" + id).inserted {
                arxiv.append(arxivCandidate(id))
            } else if let pdf, let url = URL(string: pdf), url.scheme?.hasPrefix("http") == true {
                if url.host?.contains("arxiv.org") == true, let id = LinkClassifier.arxivID(inPath: url.path) {
                    if seen.insert("arxiv:" + id).inserted { arxiv.append(arxivCandidate(id)) }
                } else if seen.insert(pdf).inserted {
                    pdfs.append(DownloadCandidate(url: url, name: baseName))
                }
            }
        }
        if arxiv.isEmpty, let ids = work["ids"] as? [String: Any], let doiStr = ids["doi"] as? String,
           let id = LinkClassifier.firstCapture(in: doiStr, pattern: #"10\.48550/arxiv\.(.+)$"#, options: .caseInsensitive) {
            arxiv.append(arxivCandidate(id))
        }
        return AlexResult(candidates: arxiv + pdfs, title: title)
    }

    static func nameFor(title: String?, work: [String: Any]) -> String {
        if let title, !title.isEmpty {
            let cleaned = title.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? Character($0) : " " }
            let words = String(cleaned).split(separator: " ").prefix(10).joined(separator: " ")
            if !words.isEmpty { return String(words.prefix(80)) }
        }
        return "paper"
    }

    // MARK: Webpage

    func resolveWebpage(_ url: URL) async throws -> LinkResolution {
        let data = try await get(url, accept: "text/html,application/xhtml+xml", maxBytes: 3_000_000)
        let html = String(decoding: data, as: UTF8.self)
        let meta = Self.citationMeta(html)
        if let pdf = meta["citation_pdf_url"], let u = URL(string: pdf, relativeTo: url)?.absoluteURL {
            let title = meta["citation_title"]
            return LinkResolution(candidates: [DownloadCandidate(url: u, name: Self.nameFor(title: title, work: [:]))],
                                  publisherURL: url, title: title)
        }
        if let arx = meta["citation_arxiv_id"], let id = LinkClassifier.bareArxivID(arx) {
            return LinkResolution(candidates: [Self.arxivCandidate(id)], publisherURL: url, title: meta["citation_title"])
        }
        if let doi = meta["citation_doi"] ?? meta["dc.identifier"], let d = LinkClassifier.bareDOI(doi) {
            var r = try await resolve(LinkClassifier.fromDOI(d))
            r.publisherURL = url
            return r
        }
        if let title = meta["citation_title"] ?? meta["og:title"] {
            if let alex = try? await openAlex(title: title), !alex.candidates.isEmpty {
                return LinkResolution(candidates: alex.candidates, publisherURL: url, title: alex.title)
            }
            return LinkResolution(candidates: [], publisherURL: url, title: title)
        }
        throw LinkImportError.notAPaper
    }

    /// Extracts `<meta name=... content=...>` pairs (lowercased names, first wins).
    static func citationMeta(_ html: String) -> [String: String] {
        var out: [String: String] = [:]
        guard let tagRe = try? NSRegularExpression(pattern: #"<meta\s[^>]*>"#, options: .caseInsensitive) else { return out }
        let ns = html as NSString
        for m in tagRe.matches(in: html, range: NSRange(location: 0, length: min(ns.length, 400_000))) {
            let tag = ns.substring(with: m.range)
            guard let name = LinkClassifier.firstCapture(in: tag, pattern: #"(?:name|property)\s*=\s*["']([^"']+)["']"#, options: .caseInsensitive),
                  let content = LinkClassifier.firstCapture(in: tag, pattern: #"content\s*=\s*["']([^"']*)["']"#, options: .caseInsensitive)
            else { continue }
            let key = name.lowercased()
            if out[key] == nil { out[key] = content.replacingOccurrences(of: "&amp;", with: "&") }
        }
        return out
    }

    // MARK: Networking

    func get(_ url: URL, accept: String, maxBytes: Int = 5_000_000) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        do {
            let (data, resp) = try await session.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if http.statusCode == 404 { throw LinkImportError.notFound }
                if http.statusCode == 403 || http.statusCode == 401 { throw LinkImportError.paywalled(publisherURL: url) }
                if !(200..<300).contains(http.statusCode) { throw LinkImportError.network("HTTP \(http.statusCode)") }
            }
            return data.count > maxBytes ? data.prefix(maxBytes) : data
        } catch let e as LinkImportError {
            throw e
        } catch let e as URLError where Self.isOffline(e) {
            throw LinkImportError.offline
        } catch {
            throw LinkImportError.network(error.localizedDescription)
        }
    }

    static func isOffline(_ e: URLError) -> Bool {
        [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost, .timedOut].contains(e.code)
    }
}
