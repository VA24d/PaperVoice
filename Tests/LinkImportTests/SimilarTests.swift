import Foundation
import Testing
@testable import LinkImport

extension NetSuites {
@Suite("Similar papers") struct SimilarTests {
    static let s2 = json(#"""
    {"recommendedPapers":[
     {"title":"Alpha Vulnerability Detection","authors":[{"name":"A One"}],"year":2024,"venue":"ICSE","externalIds":{"DOI":"10.1145/AAA","ArXiv":"2401.00001"},"openAccessPdf":{"url":"https://x.org/a.pdf"},"citationCount":5,"abstract":"abs a"},
     {"title":"Beta Paywalled","authors":[],"year":2020,"externalIds":{"DOI":"10.1109/BBB"},"citationCount":900},
     {"title":"R2Vul: the seed","externalIds":{"ArXiv":"2504.04699"}}]}
    """#)
    static let oaSeed = #"{"id":"https://openalex.org/W1","related_works":["https://openalex.org/W2","https://openalex.org/W3"]}"#
    static let oaList = json(#"""
    {"results":[
     {"title":"alpha vulnerability detection!","doi":"https://doi.org/10.1145/aaa","publication_year":2024,"cited_by_count":7,"authorships":[{"author":{"display_name":"A One"}}],"abstract_inverted_index":{"Hello":[0],"world":[1]}},
     {"title":"Gamma Only OpenAlex","doi":"https://doi.org/10.48550/arxiv.2301.99999","publication_year":2023,"cited_by_count":1}]}
    """#)

    func service(s2Code: Int = 200, cache: URL? = nil) -> SimilarPapersService {
        MockURL.requests = []
        MockURL.handler = { req in
            let u = req.url!.absoluteString
            if u.contains("semanticscholar") { return (s2Code, [:], Self.s2) }
            if u.contains("/works/doi:") { return (200, [:], json(Self.oaSeed)) }
            return (200, [:], Self.oaList)
        }
        return SimilarPapersService(session: MockURL.session(), cacheDirectory: cache, backoff: 0.01)
    }

    @Test func mergeDedupeRankAndLibrary() async throws {
        let lib = LibraryIdentity(arxivIDs: ["2301.99999v2"], dois: [], titles: [])
        let r = try await service().papers(for: SimilarQuery(arxivID: "2504.04699"), library: lib)
        #expect(r.count == 3)  // seed excluded, alpha deduped across APIs
        #expect(r[0].title == "Alpha Vulnerability Detection")
        #expect(r[0].sources == ["s2", "openalex"])
        #expect(r[0].abstract == "abs a")
        #expect(r[0].access == .arxiv)
        #expect(r.first { $0.title.hasPrefix("Beta") }?.access == .paywalled)
        #expect(r.first { $0.title.hasPrefix("Gamma") }?.inLibrary == true)
        #expect(r.first { $0.title.hasPrefix("Gamma") }?.arxivID == "2301.99999")
        #expect(r.first { $0.title.hasPrefix("Alpha") }?.inLibrary == false)
    }

    @Test func libraryMatchByTitle() {
        let lib = LibraryIdentity(titles: ["Beta: Paywalled!"])
        let p = SimilarPaper(id: "", title: "Beta Paywalled", authors: [], sources: ["s2"])
        #expect(lib.contains(p))
    }

    @Test func rateLimitedBothFailAfterOneRetry() async throws {
        MockURL.requests = []
        MockURL.handler = { _ in (429, [:], Data()) }
        let s = SimilarPapersService(session: MockURL.session(), backoff: 0.01)
        await #expect(throws: SimilarError.rateLimited) { _ = try await s.papers(for: SimilarQuery(arxivID: "1")) }
        #expect(MockURL.requests.filter { $0.url!.host!.contains("semanticscholar") }.count == 2)
    }

    @Test func s2RateLimitedStillReturnsOpenAlex() async throws {
        let r = try await service(s2Code: 429).papers(for: SimilarQuery(arxivID: "2504.04699"))
        #expect(r.count == 2 && r.allSatisfy { $0.sources == ["openalex"] })
    }

    @Test func cacheServesSecondCall() async throws {
        let dir = tempDir()
        let s = service(cache: dir)
        _ = try await s.papers(for: SimilarQuery(arxivID: "2504.04699"))
        MockURL.requests = []
        let r = try await s.papers(for: SimilarQuery(arxivID: "2504.04699"), library: LibraryIdentity(titles: ["Beta Paywalled"]))
        #expect(MockURL.requests.isEmpty)
        #expect(r.first { $0.title.hasPrefix("Beta") }?.inLibrary == true)
    }
}

}

@Suite("Live", .enabled(if: liveEnabled)) struct LiveTests {
    @Test func arxiv() async throws {
        let dir = tempDir()
        let f = try await LinkImporter().fetch("arxiv.org/abs/2504.04699", into: dir)
        print("LIVE arxiv:", f.lastPathComponent)
    }
    @Test func acm() async throws {
        do {
            let f = try await LinkImporter().fetch("https://dl.acm.org/doi/10.1145/3597503.3639121", into: tempDir())
            print("LIVE acm: ok", f.lastPathComponent)
        } catch { print("LIVE acm:", error) }
    }
    @Test func ieee() async throws {
        do {
            let f = try await LinkImporter().fetch("https://ieeexplore.ieee.org/document/10172812", into: tempDir())
            print("LIVE ieee: ok", f.lastPathComponent)
        } catch { print("LIVE ieee:", error) }
    }
    @Test func similar() async throws {
        let r = try await SimilarPapersService().papers(for: SimilarQuery(arxivID: "2504.04699"))
        print("LIVE similar count", r.count)
        print("LIVE similar sources:", r.map { $0.sources.sorted().joined(separator: "+") }.joined(separator: ","))
        for p in r.prefix(5) { print("LIVE similar:", p.title, p.sources.sorted(), p.access) }
    }
}
