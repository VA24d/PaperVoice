import Foundation
import Testing
@testable import LinkImport

@Suite("Classifier") struct ClassifierTests {
    @Test(arguments: [
        ("2504.04699", "2504.04699"), ("arXiv:2504.04699v2", "2504.04699"), ("cs/0501001", "cs/0501001"),
        ("https://arxiv.org/abs/2504.04699", "2504.04699"), ("https://arxiv.org/pdf/2504.04699v3.pdf", "2504.04699"),
        ("https://arxiv.org/html/2504.04699v1", "2504.04699"), ("https://www.alphaxiv.org/abs/2504.04699", "2504.04699"),
        ("https://arxiv.org/abs/cs/0501001", "cs/0501001"), ("https://doi.org/10.48550/arXiv.2504.04699", "2504.04699"),
    ])
    func arxiv(input: String, id: String) {
        #expect(LinkClassifier.classify(input) == .arxiv(id: id))
    }

    @Test(arguments: [
        ("https://dl.acm.org/doi/10.1145/3597503.3639121", "10.1145/3597503.3639121"),
        ("https://dl.acm.org/doi/pdf/10.1145/3597503.3639121", "10.1145/3597503.3639121"),
        ("https://dl.acm.org/doi/abs/10.1145/3597503.3639121?casa_token=x", "10.1145/3597503.3639121"),
        ("https://dl.acm.org/doi/epdf/10.1145/3597503.3639121", "10.1145/3597503.3639121"),
        ("10.1145/3597503.3639121", "10.1145/3597503.3639121"), ("doi:10.1145/3597503.3639121", "10.1145/3597503.3639121"),
        ("https://doi.org/10.1145/3597503.3639121", "10.1145/3597503.3639121"),
    ])
    func acm(input: String, doi: String) {
        #expect(LinkClassifier.classify(input) == .acm(doi: doi))
    }

    @Test(arguments: [
        "https://ieeexplore.ieee.org/document/10172812", "https://ieeexplore.ieee.org/abstract/document/10172812/",
        "ieeexplore.ieee.org/document/10172812",
    ])
    func ieee(input: String) { #expect(LinkClassifier.classify(input) == .ieee(document: "10172812")) }

    @Test func otherDOIs() {
        #expect(LinkClassifier.classify("10.1109/ICSE48619.2023.00123") == .doi("10.1109/ICSE48619.2023.00123"))
        #expect(LinkClassifier.classify("DOI: 10.1007/s10664-020-09800-1") == .doi("10.1007/s10664-020-09800-1"))
    }

    @Test func filesAndPages() {
        #expect(LinkClassifier.classify("https://example.org/papers/x.pdf") == .file(URL(string: "https://example.org/papers/x.pdf")!))
        #expect(LinkClassifier.classify("https://example.org/book.epub") == .file(URL(string: "https://example.org/book.epub")!))
        #expect(LinkClassifier.classify("https://openreview.net/forum?id=abc") == .webpage(URL(string: "https://openreview.net/forum?id=abc")!))
    }

    @Test(arguments: ["", "hello world", "https://arxiv.org/", "ftp://x.org/a.pdf", "12345", "https://example.com", "line1\nline2", "2504.469"])
    func junk(input: String) { #expect(LinkClassifier.classify(input) == nil) }
}
