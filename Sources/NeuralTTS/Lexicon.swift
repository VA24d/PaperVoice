import Foundation

/// Pronunciation override table applied to text before phonemization.
public struct Lexicon: Sendable, Equatable {

    public struct Entry: Sendable, Equatable, Hashable {
        public var pattern: String
        public var replacement: String
        public var caseSensitive: Bool

        public init(pattern: String, replacement: String, caseSensitive: Bool = false) {
            self.pattern = pattern
            self.replacement = replacement
            self.caseSensitive = caseSensitive
        }
    }

    private struct CompiledRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let replacement: String
    }

    public let entries: [Entry]
    private let rules: [CompiledRule]

    public static func == (lhs: Lexicon, rhs: Lexicon) -> Bool {
        lhs.entries == rhs.entries
    }

    public init(entries: [Entry]) {
        self.entries = entries
        self.rules = entries.compactMap { entry in
            guard !entry.pattern.isEmpty else { return nil }
            let escaped = NSRegularExpression.escapedPattern(for: entry.pattern)
            let pattern = #"(?<![A-Za-z0-9_])"# + escaped + #"(?![A-Za-z0-9_])"#
            var options: NSRegularExpression.Options = []
            if !entry.caseSensitive {
                options.insert(.caseInsensitive)
            }
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            let escapedReplacement = NSRegularExpression.escapedTemplate(for: entry.replacement)
            return CompiledRule(regex: regex, replacement: escapedReplacement)
        }
    }

    public init(_ mapping: [String: String], caseSensitive: Bool = false) {
        let sorted = mapping
            .sorted { lhs, rhs in
                if lhs.key.count != rhs.key.count {
                    return lhs.key.count > rhs.key.count
                }
                return lhs.key < rhs.key
            }
            .map { Entry(pattern: $0.key, replacement: $0.value, caseSensitive: caseSensitive) }
        self.init(entries: sorted)
    }

    public static let `default` = Lexicon(entries: [
        Entry(pattern: "arXiv", replacement: "archive", caseSensitive: false),
        Entry(pattern: "CVE", replacement: "C V E", caseSensitive: true),
        Entry(pattern: "Qwen", replacement: "Kwen", caseSensitive: false),
        Entry(pattern: "LLaMA", replacement: "Llama", caseSensitive: false),
        Entry(pattern: "GitHub", replacement: "Git Hub", caseSensitive: false),
        Entry(pattern: "BibTeX", replacement: "bib tech", caseSensitive: false),
        Entry(pattern: "LaTeX", replacement: "lay tech", caseSensitive: false),
        Entry(pattern: "PyTorch", replacement: "pie torch", caseSensitive: false),
        Entry(pattern: "NumPy", replacement: "num pie", caseSensitive: false),
        Entry(pattern: "SciPy", replacement: "sigh pie", caseSensitive: false),
        Entry(pattern: "macOS", replacement: "mac O S", caseSensitive: false),
        Entry(pattern: "iPadOS", replacement: "iPad O S", caseSensitive: false),
    ])

    /// Returns `text` with pronunciation overrides applied at word boundaries.
    public func apply(to text: String) -> String {
        guard !text.isEmpty, !rules.isEmpty else { return text }
        var result = text
        for rule in rules {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = rule.regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return result
    }
}
