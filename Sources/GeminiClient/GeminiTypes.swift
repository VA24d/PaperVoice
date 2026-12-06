import Foundation

/// A web page Gemini used via Google Search grounding.
public struct WebSource: Codable, Sendable, Hashable, Identifiable {
    public var id: String { uri }
    public let uri: String
    public let title: String

    public init(uri: String, title: String) {
        self.uri = uri
        self.title = title
    }

    public var url: URL? { URL(string: uri) }
}

public struct GeminiContent: Codable, Sendable, Hashable {
    public enum Role: String, Codable, Sendable { case user, model }
    public let role: Role
    public let text: String

    public init(role: Role, text: String) {
        self.role = role
        self.text = text
    }
}

public enum GeminiError: Error, Sendable, Equatable {
    case missingKey
    case invalidKey(String)
    case quotaExceeded(String)
    case offline
    case blocked(String)
    case modelNotFound(String)
    case http(status: Int, message: String)
    case malformed(String)
    case emptyResponse

    /// Short, human-readable text for the answer bubble.
    public var friendlyMessage: String {
        switch self {
        case .missingKey:
            return "No Gemini API key is set. Add one in Settings, or use the on-device model."
        case .invalidKey:
            return "Google rejected the API key. Check it in Settings > AI Model."
        case .quotaExceeded:
            return "The Gemini quota or rate limit was reached. Wait a minute, or check your plan in Google AI Studio."
        case .offline:
            return "Can't reach Google. Check your internet connection."
        case .blocked(let reason):
            return "Gemini declined to answer (\(reason)). Try rephrasing the question."
        case .modelNotFound:
            return "That Gemini model is not available for your key. Pick another model in Settings > AI Model."
        case .http(let status, let message):
            return "Gemini returned an error (\(status)): \(message)"
        case .malformed(let detail):
            return "Gemini sent a response the app could not read (\(detail))."
        case .emptyResponse:
            return "Gemini returned an empty answer."
        }
    }

    /// Whether a one-tap "Use on-device instead" makes sense.
    public var offersOnDeviceFallback: Bool {
        switch self {
        case .blocked, .emptyResponse: return false
        default: return true
        }
    }

    /// Maps an HTTP error body (`{"error":{"code":..,"message":..,"status":..}}`) to a typed error.
    public static func from(status: Int, body: Data) -> GeminiError {
        struct Envelope: Decodable {
            struct Inner: Decodable { let code: Int?; let message: String?; let status: String? }
            let error: Inner?
        }
        let env = try? JSONDecoder().decode(Envelope.self, from: body)
        let message = env?.error?.message ?? String(data: body.prefix(200), encoding: .utf8) ?? ""
        let code = env?.error?.status ?? ""
        let lower = message.lowercased()
        if status == 429 || code == "RESOURCE_EXHAUSTED" { return .quotaExceeded(message) }
        if status == 401 || status == 403 || code == "UNAUTHENTICATED" || code == "PERMISSION_DENIED"
            || lower.contains("api key not valid") || lower.contains("api_key_invalid") {
            return .invalidKey(message)
        }
        if status == 400 && (lower.contains("api key") || lower.contains("api_key")) { return .invalidKey(message) }
        if status == 404 || code == "NOT_FOUND" { return .modelNotFound(message) }
        return .http(status: status, message: message)
    }

    public static func from(urlError: URLError) -> GeminiError? {
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
             .dnsLookupFailed, .timedOut, .internationalRoamingOff, .dataNotAllowed:
            return .offline
        default:
            return nil
        }
    }
}
