import Foundation

public enum SimilarError: Error, Equatable, Sendable {
    case offline
    case rateLimited
    case notFound
    case network(String)
}

extension SimilarError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .offline: "You're offline."
        case .rateLimited: "The paper index is busy. Try again in a minute."
        case .notFound: "No related papers found."
        case .network(let m): "Lookup failed: \(m)"
        }
    }
}

public enum PaperAccess: String, Codable, Sendable { case arxiv, freePDF, paywalled }

public struct SimilarPaper: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var authors: [String]
    public var year: Int?
    public var venue: String?
    public var doi: String?
    public var arxivID: String?
    public var citationCount: Int?
    public var abstract: String?
    public var openPDFURL: URL?
    public var landingURL: URL?
    public var sources: Set<String>
    public var inLibrary: Bool = false

    public var access: PaperAccess {
        if arxivID != nil { return .arxiv }
        return openPDFURL != nil ? .freePDF : .paywalled
    }
    /// Text to feed `LinkImporter.fetch`.
    public var linkText: String? {
        if let arxivID { return "arXiv:\(arxivID)" }
        if let openPDFURL { return openPDFURL.absoluteString }
        return doi
    }
    public var publisherURL: URL? {
        if let doi, let u = URL(string: "https://doi.org/\(doi)") { return u }
        return landingURL
    }
}

public enum PaperRelation: String, Codable, Sendable, CaseIterable { case similar, citedBy, references }

/// What the library already holds, for "In Library" marking.
public struct LibraryIdentity: Sendable {
    public var arxivIDs: Set<String>
    public var dois: Set<String>
    public var titles: Set<String>
    public init(arxivIDs: [String] = [], dois: [String] = [], titles: [String] = []) {
        self.arxivIDs = Set(arxivIDs.map { LinkClassifier.stripVersion($0.lowercased()) })
        self.dois = Set(dois.map { $0.lowercased() })
        self.titles = Set(titles.map(SimilarPapersService.normalizeTitle))
    }
    func contains(_ p: SimilarPaper) -> Bool {
        if let a = p.arxivID?.lowercased(), arxivIDs.contains(a) { return true }
        if let d = p.doi?.lowercased(), dois.contains(d) { return true }
        return titles.contains(SimilarPapersService.normalizeTitle(p.title))
    }
}

public struct SimilarQuery: Codable, Hashable, Sendable {
    public var arxivID: String?
    public var doi: String?
    public var title: String?
    public var firstAuthor: String?
    public init(arxivID: String? = nil, doi: String? = nil, title: String? = nil, firstAuthor: String? = nil) {
        self.arxivID = arxivID; self.doi = doi; self.title = title; self.firstAuthor = firstAuthor
    }
    var cacheKey: String {
        (arxivID.map { "a-" + $0 } ?? doi.map { "d-" + $0 } ?? "t-" + SimilarPapersService.normalizeTitle(title ?? ""))
            .replacingOccurrences(of: "/", with: "_")
    }
}

public struct SimilarPapersService: Sendable {
    let session: URLSession
    let mailto: String?
    let openAlexBase: URL
    let s2Base: URL
    let backoff: TimeInterval
    let cacheDirectory: URL?
    let cacheTTL: TimeInterval

    public init(session: URLSession = .shared, mailto: String? = nil, cacheDirectory: URL? = nil,
                cacheTTL: TimeInterval = 86_400, backoff: TimeInterval = 2,
                openAlexBase: URL = URL(string: "https://api.openalex.org")!,
                s2Base: URL = URL(string: "https://api.semanticscholar.org")!) {
        self.session = session; self.mailto = mailto; self.cacheDirectory = cacheDirectory
        self.cacheTTL = cacheTTL; self.backoff = backoff; self.openAlexBase = openAlexBase; self.s2Base = s2Base
    }

    static let fields = "title,authors,year,venue,externalIds,openAccessPdf,abstract,citationCount,url"

    public func papers(for query: SimilarQuery, relation: PaperRelation = .similar,
                       library: LibraryIdentity = LibraryIdentity(), limit: Int = 20,
                       useCache: Bool = true) async throws -> [SimilarPaper] {
        let cacheName = "\(relation.rawValue)-\(query.cacheKey).json"
        if useCache, let cached = readCache(cacheName) {
            return cached.map { var p = $0; p.inLibrary = library.contains(p); return p }
        }
        async let s2: Result<[SimilarPaper], SimilarError> = capture { relation == .similar ? try await semanticScholar(query) : [] }
        async let oa: Result<[SimilarPaper], SimilarError> = capture { try await openAlex(query, relation: relation) }
        let (a, b) = await (s2, oa)
        var lists: [[SimilarPaper]] = []
        var errors: [SimilarError] = []
        for r in [a, b] { switch r { case .success(let l): lists.append(l); case .failure(let e): errors.append(e) } }
        let merged = Self.merge(lists, seed: query, library: library, limit: limit)
        if merged.isEmpty {
            if let e = errors.first(where: { $0 == .offline }) ?? errors.first(where: { $0 == .rateLimited }) ?? errors.first { throw e }
            throw SimilarError.notFound
        }
        if errors.isEmpty { writeCache(cacheName, merged) }
        return merged
    }

    private func capture(_ body: () async throws -> [SimilarPaper]) async -> Result<[SimilarPaper], SimilarError> {
        do { return .success(try await body()) }
        catch let e as SimilarError { return .failure(e) }
        catch { return .failure(.network(error.localizedDescription)) }
    }

    // MARK: Merge / rank

    public static func normalizeTitle(_ t: String) -> String {
        let folded = t.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    public static func merge(_ lists: [[SimilarPaper]], seed: SimilarQuery, library: LibraryIdentity, limit: Int) -> [SimilarPaper] {
        var out: [SimilarPaper] = []
        var byDOI: [String: Int] = [:], byArxiv: [String: Int] = [:], byTitle: [String: Int] = [:]
        let seedTitle = seed.title.map(normalizeTitle)
        for list in lists {
            for var p in list {
                p.doi = p.doi?.lowercased()
                p.arxivID = p.arxivID.map { LinkClassifier.stripVersion($0) }
                let nt = normalizeTitle(p.title)
                if nt.isEmpty { continue }
                if let s = seedTitle, nt == s { continue }
                if let a = seed.arxivID, p.arxivID == a { continue }
                if let d = seed.doi?.lowercased(), p.doi == d { continue }
                let idx = p.doi.flatMap { byDOI[$0] } ?? p.arxivID.flatMap { byArxiv[$0] } ?? byTitle[nt]
                if let i = idx {
                    var e = out[i]
                    e.sources.formUnion(p.sources)
                    e.doi = e.doi ?? p.doi; e.arxivID = e.arxivID ?? p.arxivID
                    e.year = e.year ?? p.year; e.venue = e.venue ?? p.venue
                    e.abstract = e.abstract ?? p.abstract; e.openPDFURL = e.openPDFURL ?? p.openPDFURL
                    e.landingURL = e.landingURL ?? p.landingURL
                    e.citationCount = max(e.citationCount ?? 0, p.citationCount ?? 0)
                    if e.authors.isEmpty { e.authors = p.authors }
                    out[i] = e
                    if let d = e.doi { byDOI[d] = i }
                    if let a = e.arxivID { byArxiv[a] = i }
                } else {
                    out.append(p)
                    let i = out.count - 1
                    if let d = p.doi { byDOI[d] = i }
                    if let a = p.arxivID { byArxiv[a] = i }
                    byTitle[nt] = i
                }
            }
        }
        for i in out.indices { out[i].inLibrary = library.contains(out[i]); out[i].id = key(out[i]) }
        out.sort { score($0) > score($1) }
        return Array(out.prefix(limit))
    }

    static func key(_ p: SimilarPaper) -> String {
        p.doi.map { "doi:" + $0 } ?? p.arxivID.map { "arxiv:" + $0 } ?? "t:" + normalizeTitle(p.title)
    }

    static func score(_ p: SimilarPaper) -> Double {
        let year = Double(max(0, (p.year ?? 2000) - 2000))
        return Double(p.sources.count) * 100 + log10(1 + Double(p.citationCount ?? 0)) * 5 + year * 0.4
    }

    // MARK: Semantic Scholar

    func semanticScholar(_ q: SimilarQuery) async throws -> [SimilarPaper] {
        var paperID: String?
        if let a = q.arxivID { paperID = "arXiv:\(a)" }
        else if let d = q.doi { paperID = "DOI:\(d)" }
        else if let t = q.title {
            var c = URLComponents(url: s2Base.appendingPathComponent("graph/v1/paper/search"), resolvingAgainstBaseURL: false)!
            c.queryItems = [URLQueryItem(name: "query", value: t), URLQueryItem(name: "limit", value: "1"), URLQueryItem(name: "fields", value: "paperId")]
            let d = try await get(c.url!)
            if let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let first = (o["data"] as? [[String: Any]])?.first,
               let id = first["paperId"] as? String { paperID = id }
        }
        guard let paperID else { return [] }
        var c = URLComponents(url: s2Base.appendingPathComponent("recommendations/v1/papers/forpaper/\(paperID)"), resolvingAgainstBaseURL: false)!
        c.percentEncodedPath = "/recommendations/v1/papers/forpaper/" + (paperID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? paperID)
        c.queryItems = [URLQueryItem(name: "fields", value: Self.fields), URLQueryItem(name: "limit", value: "30")]
        let data = try await get(c.url!)
        return Self.parseS2(data)
    }

    static func parseS2(_ data: Data) -> [SimilarPaper] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = o["recommendedPapers"] as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let title = w["title"] as? String, !title.isEmpty else { return nil }
            let ext = w["externalIds"] as? [String: Any] ?? [:]
            let venue = (w["venue"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let pdf = ((w["openAccessPdf"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))
            return SimilarPaper(
                id: "", title: title,
                authors: (w["authors"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String },
                year: w["year"] as? Int, venue: venue,
                doi: ext["DOI"] as? String, arxivID: ext["ArXiv"] as? String,
                citationCount: w["citationCount"] as? Int, abstract: w["abstract"] as? String,
                openPDFURL: pdf, landingURL: (w["url"] as? String).flatMap(URL.init(string:)), sources: ["s2"])
        }
    }

    // MARK: OpenAlex

    func openAlex(_ q: SimilarQuery, relation: PaperRelation) async throws -> [SimilarPaper] {
        guard let seed = try await openAlexSeed(q) else { return [] }
        let select = "id,title,display_name,authorships,publication_year,primary_location,doi,ids,cited_by_count,best_oa_location,locations,abstract_inverted_index,related_works"
        switch relation {
        case .similar:
            let ids = (seed["related_works"] as? [String] ?? []).prefix(25).compactMap { $0.split(separator: "/").last.map(String.init) }
            guard !ids.isEmpty else { return [] }
            return try await alexList(filter: "openalex:" + ids.joined(separator: "|"), select: select, sort: nil)
        case .citedBy:
            guard let id = (seed["id"] as? String)?.split(separator: "/").last else { return [] }
            return try await alexList(filter: "cites:\(id)", select: select, sort: "cited_by_count:desc")
        case .references:
            guard let id = (seed["id"] as? String)?.split(separator: "/").last else { return [] }
            return try await alexList(filter: "cited_by:\(id)", select: select, sort: "cited_by_count:desc")
        }
    }

    func alexURL(_ path: String, _ items: [URLQueryItem]) -> URL {
        var c = URLComponents(url: openAlexBase, resolvingAgainstBaseURL: false)!
        c.percentEncodedPath = path
        var q = items
        if let mailto, !mailto.isEmpty { q.append(URLQueryItem(name: "mailto", value: mailto)) }
        c.queryItems = q
        return c.url!
    }

    func openAlexSeed(_ q: SimilarQuery) async throws -> [String: Any]? {
        var doi = q.doi
        if doi == nil, let a = q.arxivID { doi = "10.48550/arxiv.\(a)" }
        if let doi {
            let esc = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi
            if let d = try? await get(alexURL("/works/doi:\(esc)", [])),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return o }
        }
        guard let title = q.title, !title.isEmpty else { return nil }
        let d = try await get(alexURL("/works", [URLQueryItem(name: "search", value: title), URLQueryItem(name: "per-page", value: "1")]))
        return ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["results"] as? [[String: Any]])?.first
    }

    func alexList(filter: String, select: String, sort: String?) async throws -> [SimilarPaper] {
        var items = [URLQueryItem(name: "filter", value: filter), URLQueryItem(name: "per-page", value: "30"),
                     URLQueryItem(name: "select", value: select)]
        if let sort { items.append(URLQueryItem(name: "sort", value: sort)) }
        let d = try await get(alexURL("/works", items))
        return Self.parseOpenAlex(d)
    }

    static func parseOpenAlex(_ data: Data) -> [SimilarPaper] {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = o["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { w in
            guard let title = (w["title"] as? String) ?? (w["display_name"] as? String), !title.isEmpty else { return nil }
            let parsed = LinkResolver.parseWork(w)
            var arxiv: String?
            var pdf: URL?
            for c in parsed.candidates {
                if c.url.host?.contains("arxiv.org") == true { arxiv = arxiv ?? LinkClassifier.arxivID(inPath: c.url.path) }
                else { pdf = pdf ?? c.url }
            }
            var doi = (w["doi"] as? String).map { $0.replacingOccurrences(of: "https://doi.org/", with: "") }
            if let d = doi, d.lowercased().hasPrefix("10.48550/arxiv.") {
                arxiv = arxiv ?? String(d.dropFirst("10.48550/arxiv.".count)); doi = nil
            }
            let venue = ((w["primary_location"] as? [String: Any])?["source"] as? [String: Any])?["display_name"] as? String
            return SimilarPaper(
                id: "", title: title,
                authors: (w["authorships"] as? [[String: Any]] ?? []).compactMap { ($0["author"] as? [String: Any])?["display_name"] as? String },
                year: w["publication_year"] as? Int, venue: venue, doi: doi, arxivID: arxiv,
                citationCount: w["cited_by_count"] as? Int,
                abstract: reconstructAbstract(w["abstract_inverted_index"] as? [String: [Int]]),
                openPDFURL: pdf,
                landingURL: ((w["primary_location"] as? [String: Any])?["landing_page_url"] as? String).flatMap(URL.init(string:)),
                sources: ["openalex"])
        }
    }

    static func reconstructAbstract(_ inv: [String: [Int]]?) -> String? {
        guard let inv, !inv.isEmpty else { return nil }
        var words: [(Int, String)] = []
        for (w, pos) in inv { for p in pos { words.append((p, w)) } }
        return words.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
    }

    // MARK: Network (one back-off on 429)

    func get(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(LinkResolver.userAgent, forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30
        for attempt in 0..<2 {
            do {
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                if code == 429 {
                    if attempt == 0 { try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000)); continue }
                    throw SimilarError.rateLimited
                }
                if code == 404 { throw SimilarError.notFound }
                if !(200..<300).contains(code) { throw SimilarError.network("HTTP \(code)") }
                return data
            } catch let e as SimilarError { throw e }
            catch let e as URLError where LinkResolver.isOffline(e) { throw SimilarError.offline }
            catch { throw SimilarError.network(error.localizedDescription) }
        }
        throw SimilarError.rateLimited
    }

    // MARK: Cache (one day)

    private func readCache(_ name: String) -> [SimilarPaper]? {
        guard let dir = cacheDirectory else { return nil }
        let url = dir.appendingPathComponent(name)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attrs[.modificationDate] as? Date, Date().timeIntervalSince(date) < cacheTTL,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([SimilarPaper].self, from: data)
    }

    private func writeCache(_ name: String, _ papers: [SimilarPaper]) {
        guard let dir = cacheDirectory else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(papers) { try? data.write(to: dir.appendingPathComponent(name), options: .atomic) }
    }
}
