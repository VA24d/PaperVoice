import Foundation

/// What one SSE event contributes to the answer.
public struct GeminiStreamUpdate: Sendable, Equatable {
    public var textDelta: String = ""
    public var webSources: [WebSource] = []
    public var searchQueries: [String] = []
    public var finishReason: String?
    public var blockReason: String?

    public init() {}
}

/// Incremental parser for `alt=sse` streams. Feed lines (without terminators) from `URLSession.AsyncBytes.lines`.
public struct GeminiSSEParser: Sendable {
    public init() {}

    /// Gemini sends each event as a single-line `data: {json}`. `URLSession.AsyncBytes.lines` drops blank
    /// lines, so events cannot be delimited by them; every `data:` line is parsed as its own event.
    public mutating func feed(line: String) throws -> GeminiStreamUpdate? {
        guard line.hasPrefix("data:") else { return nil }
        var v = line.dropFirst(5)
        if v.first == " " { v = v.dropFirst() }
        let payload = String(v).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload.isEmpty || payload == "[DONE]" { return nil }
        return try Self.parseEvent(Data(payload.utf8))
    }

    /// Kept for symmetry with line-delimited feeds; nothing is buffered.
    public mutating func finish() throws -> GeminiStreamUpdate? { nil }

    /// Parses one `GenerateContentResponse` JSON object.
    public static func parseEvent(_ data: Data) throws -> GeminiStreamUpdate {
        struct Response: Decodable {
            struct Part: Decodable { let text: String?; let thought: Bool? }
            struct Content: Decodable { let parts: [Part]? }
            struct Chunk: Decodable {
                struct Web: Decodable { let uri: String?; let title: String? }
                let web: Web?
            }
            struct Grounding: Decodable {
                let groundingChunks: [Chunk]?
                let webSearchQueries: [String]?
            }
            struct Candidate: Decodable {
                let content: Content?
                let finishReason: String?
                let groundingMetadata: Grounding?
            }
            struct Feedback: Decodable { let blockReason: String? }
            struct APIError: Decodable { let code: Int?; let message: String?; let status: String? }
            let candidates: [Candidate]?
            let promptFeedback: Feedback?
            let error: APIError?
        }

        let resp: Response
        do {
            resp = try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw GeminiError.malformed("bad JSON")
        }
        if let e = resp.error {
            throw GeminiError.from(status: e.code ?? 500, body: data)
        }
        var update = GeminiStreamUpdate()
        update.blockReason = resp.promptFeedback?.blockReason
        if let cand = resp.candidates?.first {
            for part in cand.content?.parts ?? [] where part.thought != true {
                if let t = part.text { update.textDelta += t }
            }
            update.finishReason = cand.finishReason
            if let g = cand.groundingMetadata {
                update.webSources = (g.groundingChunks ?? []).compactMap { c in
                    guard let uri = c.web?.uri, !uri.isEmpty else { return nil }
                    let title = (c.web?.title).flatMap { $0.isEmpty ? nil : $0 } ?? (URL(string: uri)?.host ?? uri)
                    return WebSource(uri: uri, title: title)
                }
                update.searchQueries = g.webSearchQueries ?? []
            }
        }
        return update
    }
}

/// Accumulates updates into the running answer.
public struct GeminiAnswerAccumulator: Sendable {
    public private(set) var text = ""
    public private(set) var webSources: [WebSource] = []
    public private(set) var searchQueries: [String] = []
    public private(set) var finishReason: String?
    public private(set) var blockReason: String?

    public init() {}

    public mutating func apply(_ u: GeminiStreamUpdate) {
        text += u.textDelta
        for s in u.webSources where !webSources.contains(where: { $0.uri == s.uri }) {
            webSources.append(s)
        }
        for q in u.searchQueries where !searchQueries.contains(q) { searchQueries.append(q) }
        if let f = u.finishReason { finishReason = f }
        if let b = u.blockReason { blockReason = b }
    }

    /// Throws the right error if nothing usable came back.
    public func validate() throws {
        if let b = blockReason, text.isEmpty { throw GeminiError.blocked(b.lowercased().replacingOccurrences(of: "_", with: " ")) }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let f = finishReason, f == "SAFETY" || f == "PROHIBITED_CONTENT" || f == "BLOCKLIST" || f == "RECITATION" {
                throw GeminiError.blocked(f.lowercased())
            }
            throw GeminiError.emptyResponse
        }
    }
}
