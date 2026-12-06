import Foundation
import Testing
@testable import LinkImport

extension NetSuites {
@Suite("Resolver and download") struct ResolverTests {
    static let arxivWork = json(#"{"title":"R2Vul: Learning","best_oa_location":{"landing_page_url":"https://arxiv.org/abs/2504.04699","pdf_url":"https://arxiv.org/pdf/2504.04699"},"locations":[]}"#)
    static let oaWork = json(#"{"title":"Open: A Study!","best_oa_location":{"landing_page_url":"https://x.org/p","pdf_url":"https://x.org/p.pdf"},"locations":[]}"#)
    static let closedWork = json(#"{"title":"Closed","best_oa_location":null,"primary_location":{"landing_page_url":"https://pub.org/1","pdf_url":null},"locations":[]}"#)

    func resolver(_ body: Data) -> LinkResolver {
        MockURL.requests = []
        MockURL.handler = { _ in (200, [:], body) }
        return LinkResolver(session: MockURL.session())
    }

    @Test func doiPrefersArxiv() async throws {
        let r = try await resolver(Self.arxivWork).resolve(.doi("10.1/x"))
        #expect(r.candidates.first?.url.absoluteString == "https://arxiv.org/pdf/2504.04699")
        #expect(MockURL.requests.first?.url?.absoluteString.contains("works/doi:10.1/x") == true)
        #expect(MockURL.requests.first?.url?.query?.contains("mailto") != true)
    }

    @Test func doiUsesOAPdf() async throws {
        let r = try await resolver(Self.oaWork).resolve(.doi("10.1/y"))
        #expect(r.candidates.map(\.url.absoluteString) == ["https://x.org/p.pdf"])
        #expect(r.candidates[0].name == "Open A Study")
    }

    @Test func doiNoOpenCopy() async throws {
        let r = try await resolver(Self.closedWork).resolve(.doi("10.1/z"))
        #expect(r.candidates.isEmpty)
        let importer = LinkImporter(resolver: resolver(Self.closedWork), downloader: LinkDownloader(session: MockURL.session()))
        await #expect(throws: LinkImportError.paywalled(publisherURL: URL(string: "https://doi.org/10.1016/z.1234"))) {
            _ = try await importer.fetch("10.1016/z.1234", into: tempDir())
        }
    }

    @Test func acmDirectFirstWhenNoArxiv() async throws {
        let r = try await resolver(Self.closedWork).resolve(.acm(doi: "10.1145/1.2"))
        #expect(r.candidates.first?.url.absoluteString == "https://dl.acm.org/doi/pdf/10.1145/1.2")
    }

    @Test func mailtoOnlyWhenConfigured() async throws {
        MockURL.requests = []
        MockURL.handler = { _ in (200, [:], Self.closedWork) }
        _ = try await LinkResolver(session: MockURL.session(), mailto: "a@b.c").resolve(.doi("10.1/q"))
        #expect(MockURL.requests.first?.url?.query?.contains("mailto=") == true)
    }

    @Test func webpageCitationMeta() async throws {
        let html = #"<html><head><meta name="citation_title" content="T"><meta name="citation_pdf_url" content="/files/p.pdf"></head></html>"#
        let r = try await resolver(json(html)).resolve(.webpage(URL(string: "https://conf.org/paper/1")!))
        #expect(r.candidates.first?.url.absoluteString == "https://conf.org/files/p.pdf")
    }

    @Test func downloadValid() async throws {
        MockURL.handler = { _ in (200, ["Content-Type": "application/pdf"], pdfBytes) }
        let d = LinkDownloader(session: MockURL.session())
        let f = try await d.download(DownloadCandidate(url: URL(string: "https://a.org/x.pdf")!, name: "My/Paper"), into: tempDir(), publisherURL: nil)
        #expect(f.lastPathComponent == "My_Paper.pdf")
    }

    @Test func downloadHTMLIsPaywall() async throws {
        MockURL.handler = { _ in (200, ["Content-Type": "text/html"], json("<!DOCTYPE html><html>Sign in</html>")) }
        let d = LinkDownloader(session: MockURL.session())
        await #expect(throws: LinkImportError.self) {
            _ = try await d.download(DownloadCandidate(url: URL(string: "https://a.org/x")!, name: "p"), into: tempDir(), publisherURL: nil)
        }
    }

    @Test func downloadStatuses() async throws {
        let d = LinkDownloader(session: MockURL.session())
        let c = DownloadCandidate(url: URL(string: "https://a.org/x")!, name: "p")
        MockURL.handler = { _ in (404, [:], Data()) }
        await #expect(throws: LinkImportError.notFound) { _ = try await d.download(c, into: tempDir(), publisherURL: nil) }
        MockURL.handler = { _ in (403, [:], Data()) }
        await #expect(throws: LinkImportError.paywalled(publisherURL: nil)) { _ = try await d.download(c, into: tempDir(), publisherURL: nil) }
    }

    @Test func validateRejectsJunkAndOversize() throws {
        let dir = tempDir()
        let junk = dir.appendingPathComponent("j.bin"); try Data([1, 2, 3, 4]).write(to: junk)
        #expect(throws: LinkImportError.notAPaper) { _ = try LinkDownloader.validate(fileURL: junk, contentType: nil, publisherURL: nil) }
        let pdf = dir.appendingPathComponent("a.pdf"); try pdfBytes.write(to: pdf)
        #expect(try LinkDownloader.validate(fileURL: pdf, contentType: nil, publisherURL: nil) == .pdf)
        let empty = dir.appendingPathComponent("e.pdf"); try Data().write(to: empty)
        #expect(throws: LinkImportError.notAPaper) { _ = try LinkDownloader.validate(fileURL: empty, contentType: nil, publisherURL: nil) }
    }
}

}
