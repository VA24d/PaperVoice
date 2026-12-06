import Foundation
import Testing

final class MockURL: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, [String: String], Data))?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let (code, headers, body) = Self.handler?(request) ?? (404, [:], Data())
        let resp = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [MockURL.self]
        return URLSession(configuration: c)
    }
}

func json(_ s: String) -> Data { Data(s.utf8) }
let pdfBytes = Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n".utf8)
let liveEnabled = ProcessInfo.processInfo.environment["PAPERVOICE_LINK_IT"] == "1"
func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("linkimport-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Parent suite so tests sharing the global URLProtocol handler never run in parallel.
@Suite("Network mocks", .serialized) struct NetSuites {}
