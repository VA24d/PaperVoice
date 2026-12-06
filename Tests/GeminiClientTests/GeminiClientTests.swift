import Foundation
import PaperModel
import PaperQA
import Testing
@testable import GeminiClient

// MARK: - Mock URLProtocol

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var lastRequest: URLRequest?
    nonisolated(unsafe) static var lastBody: Data?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        if let s = request.httpBodyStream {
            s.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: 4096); if n <= 0 { break }; d.append(buf, count: n) }
            s.close(); Self.lastBody = d
        } else { Self.lastBody = request.httpBody }
        let (status, data) = Self.handler?(request) ?? (500, Data())
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func mockSession() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: c)
}

let modelsJSON = """
{"models":[
 {"name":"models/gemini-2.0-flash","displayName":"Gemini 2.0 Flash","inputTokenLimit":1048576,"outputTokenLimit":8192,"supportedGenerationMethods":["generateContent","countTokens"]},
 {"name":"models/gemini-2.5-flash","displayName":"Gemini 2.5 Flash","inputTokenLimit":1048576,"outputTokenLimit":65536,"supportedGenerationMethods":["generateContent"]},
 {"name":"models/gemini-2.5-flash-lite","displayName":"Gemini 2.5 Flash-Lite","inputTokenLimit":1048576,"supportedGenerationMethods":["generateContent"]},
 {"name":"models/gemini-2.5-pro","displayName":"Gemini 2.5 Pro","inputTokenLimit":1048576,"supportedGenerationMethods":["generateContent"]},
 {"name":"models/gemini-3-flash-preview","displayName":"Gemini 3 Flash Preview","inputTokenLimit":1048576,"supportedGenerationMethods":["generateContent"]},
 {"name":"models/gemini-2.5-flash-preview-tts","displayName":"TTS","supportedGenerationMethods":["generateContent"]},
 {"name":"models/text-embedding-004","displayName":"Embedding","supportedGenerationMethods":["embedContent"]},
 {"name":"models/gemma-3-27b-it","displayName":"Gemma","supportedGenerationMethods":["generateContent"]}
],"nextPageToken":""}
"""

let sseFixture = """
data: {"candidates":[{"content":{"role":"model","parts":[{"text":"The method uses SFT [1]"}]}}]}

data: {"candidates":[{"content":{"role":"model","parts":[{"text":" and DPO [2][3]."}]},"finishReason":"STOP","groundingMetadata":{"webSearchQueries":["dpo paper"],"groundingChunks":[{"web":{"uri":"https://vertexaisearch.cloud.google.com/grounding-api-redirect/abc","title":"arxiv.org"}},{"web":{"uri":"https://example.com/x","title":"Example"}},{"web":{"uri":"https://example.com/x","title":"Example"}}]}}]}

"""

// MARK: - Fixtures

func samplePaper() -> Paper {
    let h = Block(id: "h1", kind: .heading(level: 1, number: "1", text: "Method"), pageIndex: 0)
    let p = Block(id: "p1", kind: .paragraph([.text("We fine-tune with SFT then apply DPO preference optimisation.")]), pageIndex: 0)
    let eq = Block(id: "eq1", kind: .equation(Equation(latex: #"\mathcal{L}=-\log P(y|x)"#, number: "(1)")), pageIndex: 1)
    let t = Block(id: "t1", kind: .table(Table(
        label: "Table 1", caption: [.text("Results.")],
        rows: [
            [TableCell(content: [.text("Model")], isHeader: true), TableCell(content: [.text("F1")], isHeader: true)],
            [TableCell(content: [.text("Ours")]), TableCell(content: [.text("83.5")])],
        ], headerRowCount: 1)), pageIndex: 1)
    return Paper(title: "Demo Paper", authors: ["A. One"], source: .arxivHTML, blocks: [h, p, eq, t])
}

@Suite("GeminiClient", .serialized)
struct GeminiClientTests {

    // MARK: Models

    @Test func modelListFiltersAndSorts() throws {
        let (models, token) = try GeminiModelCatalog.parse(Data(modelsJSON.utf8))
        #expect(token == nil)
        let ids = Set(models.map(\.id))
        #expect(ids == ["gemini-2.0-flash", "gemini-2.5-flash", "gemini-2.5-pro", "gemini-3-flash-preview"])
        let sorted = GeminiModelCatalog.sorted(models)
        #expect(sorted.first?.id == "gemini-3-flash-preview")
        #expect(models.first(where: { $0.id == "gemini-2.5-pro" })?.displayName == "Gemini 2.5 Pro")
    }

    @Test func defaultIsNewestFlash() throws {
        let (models, _) = try GeminiModelCatalog.parse(Data(modelsJSON.utf8))
        #expect(GeminiModelCatalog.defaultModel(in: models)?.id == "gemini-3-flash-preview")
        let stable = models.filter { !$0.isPreview }
        #expect(GeminiModelCatalog.defaultModel(in: stable)?.id == "gemini-2.5-flash")
        #expect(GeminiModelCatalog.defaultModel(in: []) == nil)
    }

    @Test func budgetDerivedFromInputTokenLimit() {
        let big = GeminiModelCatalog.contextCharacterBudget(inputTokenLimit: 1_048_576)
        #expect(big == 1_200_000)
        let small = GeminiModelCatalog.contextCharacterBudget(inputTokenLimit: 32_768)
        #expect(small < 80_000 && small > 20_000)
        #expect(GeminiModelCatalog.contextCharacterBudget(inputTokenLimit: nil) == 1_200_000)
    }

    // MARK: Request builder

    @Test func requestShapeWithAndWithoutSearch() throws {
        let b = GeminiRequestBuilder()
        let contents = [GeminiContent(role: .user, text: "hi"), GeminiContent(role: .model, text: "yo")]
        let req = try b.streamRequest(apiKey: "KEY", modelID: "gemini-2.5-flash", instructions: "sys", contents: contents, webSearch: true)
        #expect(req.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
        #expect(req.value(forHTTPHeaderField: "x-goog-api-key") == "KEY")
        #expect(req.url?.absoluteString.contains("KEY") == false)
        let json = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
        let tools = json["tools"] as! [[String: Any]]
        #expect(tools.count == 1 && tools[0]["google_search"] != nil)
        let c = json["contents"] as! [[String: Any]]
        #expect(c.count == 2 && c[1]["role"] as? String == "model")
        #expect(((json["systemInstruction"] as! [String: Any])["parts"] as! [[String: Any]])[0]["text"] as? String == "sys")

        let noSearch = try JSONSerialization.jsonObject(with: b.body(instructions: "s", contents: contents, webSearch: false)) as! [String: Any]
        #expect(noSearch["tools"] == nil)
    }

    @Test func listRequestUsesHeaderAndPaging() {
        let r = GeminiRequestBuilder().listModelsRequest(apiKey: "K", pageToken: "tok")
        #expect(r.value(forHTTPHeaderField: "x-goog-api-key") == "K")
        #expect(r.url?.query?.contains("pageToken=tok") == true)
    }

    // MARK: SSE + grounding

    @Test func sseParsingAccumulatesTextAndGrounding() throws {
        var parser = GeminiSSEParser()
        var acc = GeminiAnswerAccumulator()
        for line in sseFixture.components(separatedBy: "\n") {
            if let u = try parser.feed(line: line) { acc.apply(u) }
        }
        if let u = try parser.finish() { acc.apply(u) }
        #expect(acc.text == "The method uses SFT [1] and DPO [2][3].")
        #expect(acc.webSources.count == 2)
        #expect(acc.webSources[0].title == "arxiv.org")
        #expect(acc.webSources[1].url?.host == "example.com")
        #expect(acc.searchQueries == ["dpo paper"])
        #expect(acc.finishReason == "STOP")
        try acc.validate()
    }

    @Test func thoughtPartsAreSkipped() throws {
        let u = try GeminiSSEParser.parseEvent(Data(#"{"candidates":[{"content":{"parts":[{"text":"thinking","thought":true},{"text":"answer"}]}}]}"#.utf8))
        #expect(u.textDelta == "answer")
    }

    @Test func blockedPromptThrows() throws {
        let u = try GeminiSSEParser.parseEvent(Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8))
        var acc = GeminiAnswerAccumulator(); acc.apply(u)
        #expect(throws: GeminiError.blocked("safety")) { try acc.validate() }
    }

    @Test func errorMapping() {
        func body(_ s: String) -> Data { Data(s.utf8) }
        #expect(GeminiError.from(status: 400, body: body(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#)) == .invalidKey("API key not valid. Please pass a valid API key."))
        if case .quotaExceeded = GeminiError.from(status: 429, body: body(#"{"error":{"code":429,"message":"quota","status":"RESOURCE_EXHAUSTED"}}"#)) {} else { Issue.record("expected quota") }
        if case .modelNotFound = GeminiError.from(status: 404, body: body(#"{"error":{"message":"no model","status":"NOT_FOUND"}}"#)) {} else { Issue.record("expected 404") }
        #expect(GeminiError.from(urlError: URLError(.notConnectedToInternet)) == .offline)
        #expect(GeminiError.offline.offersOnDeviceFallback)
        #expect(!GeminiError.blocked("x").offersOnDeviceFallback)
    }

    // MARK: Client against mocked URLProtocol

    @Test func listModelsViaMock() async throws {
        MockURLProtocol.handler = { _ in (200, Data(modelsJSON.utf8)) }
        let models = try await GeminiClient(apiKey: "K", session: mockSession()).listModels()
        #expect(models.map(\.id).contains("gemini-2.5-pro"))
        #expect(MockURLProtocol.lastRequest?.value(forHTTPHeaderField: "x-goog-api-key") == "K")
    }

    @Test func badKeyViaMock() async {
        MockURLProtocol.handler = { _ in (400, Data(#"{"error":{"code":400,"message":"API key not valid","status":"INVALID_ARGUMENT"}}"#.utf8)) }
        await #expect(throws: GeminiError.invalidKey("API key not valid")) {
            _ = try await GeminiClient(apiKey: "bad", session: mockSession()).listModels()
        }
    }

    @Test func streamViaMock() async throws {
        MockURLProtocol.handler = { _ in (200, Data(sseFixture.utf8)) }
        let client = GeminiClient(apiKey: "K", session: mockSession())
        var last: GeminiAnswerAccumulator?
        var updates = 0
        for try await acc in client.streamAnswer(modelID: "gemini-2.5-flash", instructions: "s", contents: [GeminiContent(role: .user, text: "q")], webSearch: true) {
            last = acc; updates += 1
        }
        #expect(updates == 2)
        #expect(last?.text.hasSuffix("[2][3].") == true)
        #expect(last?.webSources.count == 2)
        let body = try JSONSerialization.jsonObject(with: MockURLProtocol.lastBody ?? Data()) as? [String: Any]
        #expect(body?["tools"] != nil)
    }

    @Test func streamQuotaErrorViaMock() async {
        MockURLProtocol.handler = { _ in (429, Data(#"{"error":{"code":429,"message":"Quota exceeded","status":"RESOURCE_EXHAUSTED"}}"#.utf8)) }
        let client = GeminiClient(apiKey: "K", session: mockSession())
        do {
            for try await _ in client.streamAnswer(modelID: "m", instructions: "s", contents: [], webSearch: false) {}
            Issue.record("expected error")
        } catch let e as GeminiError {
            if case .quotaExceeded = e {} else { Issue.record("wrong error \(e)") }
        } catch { Issue.record("wrong error \(error)") }
    }

    // MARK: Context + citations

    @Test func fullPaperContextWhenWithinBudget() {
        let paper = samplePaper()
        let chunks = GeminiContextBuilder.chunker.chunk(paper: paper)
        let hist = [QAHistoryTurn(question: "Q1", answer: "A1 [1]")]
        let plan = GeminiContextBuilder(characterBudget: 100_000, webSearch: true)
            .plan(paper: paper, chunks: chunks, question: "What is Table 1?", history: hist, pinnedBlockID: nil, fallbackResults: { Issue.record("no fallback expected"); return [] })
        #expect(plan.mode == .fullPaper)
        #expect(plan.citations.count == chunks.count)
        let ctx = plan.contents[0].text
        #expect(ctx.contains("[1]"))
        #expect(ctx.contains("Model: Ours") || ctx.contains("F1: 83.5") || ctx.contains("83.5"))
        #expect(ctx.contains(#"\mathcal{L}"#))
        #expect(plan.contents.map(\.role) == [.user, .model, .user, .model, .user])
        #expect(plan.contents.last?.text == "What is Table 1?")
        #expect(plan.instructions.contains("Google Search"))
    }

    @Test func fallsBackToRetrievalOverBudget() {
        let paper = samplePaper()
        let chunks = GeminiContextBuilder.chunker.chunk(paper: paper)
        let retriever = Retriever(paper: paper)
        let plan = GeminiContextBuilder(characterBudget: 100)
            .plan(paper: paper, chunks: chunks, question: "DPO preference", history: [], pinnedBlockID: nil,
                  fallbackResults: { retriever.retrieve(query: "DPO preference", topK: 10) })
        #expect(plan.mode == .retrieved)
        #expect(plan.contents.count == 1)
        #expect(!plan.citations.isEmpty)
        #expect(!plan.instructions.contains("Google Search"))
    }

    @Test func citationsMapToBlocksAndPrune() {
        let paper = samplePaper()
        let chunks = GeminiContextBuilder.chunker.chunk(paper: paper)
        let plan = GeminiContextBuilder(characterBudget: 100_000)
            .plan(paper: paper, chunks: chunks, question: "Explain Table 1", history: [], pinnedBlockID: nil, fallbackResults: { [] })
        let answer = "Results are in the table [1]. Unknown [99]."
        let cited = GeminiContextBuilder.citedSources(in: answer, from: plan.citations)
        #expect(cited.map(\.index) == [1])
        #expect(cited[0].blockIDs.contains("t1") || cited[0].blockIDs.contains("p1"))
        // Explicit "Table 1" in the question points the chip at the table block.
        let withTable = plan.citations.first(where: { $0.blockIDs.contains("t1") })
        #expect(withTable?.primaryBlockID == "t1")
        // Speech stripping works with sparse indices when sourceCount is the max index.
        let spoken = CitationParser.stripCitationsForSpeech("See [12] now.", sourceCount: 12)
        #expect(spoken == "See now.")
    }

    @Test func pinnedBlockAddsHint() {
        let paper = samplePaper()
        let chunks = GeminiContextBuilder.chunker.chunk(paper: paper)
        let plan = GeminiContextBuilder(characterBudget: 100_000)
            .plan(paper: paper, chunks: chunks, question: "Explain this", history: [], pinnedBlockID: "eq1", fallbackResults: { [] })
        #expect(plan.contents.last?.text.contains("selected passage [") == true)
    }

    // MARK: Live (opt-in)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GEMINI_API_KEY"] != nil))
    func liveListModels() async throws {
        let key = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]!
        let models = try await GeminiClient(apiKey: key).listModels()
        #expect(GeminiModelCatalog.defaultModel(in: models) != nil)
    }
}
