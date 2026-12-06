import Foundation
import PaperModel

/// Finds abbreviations a paper defines ("vulnerability detection (VD)", "Large Language Models (LLMs)")
/// and rewrites spoken text so a listener hears words instead of spelled letters:
/// the "(VD)" after a definition is dropped, and later "VD" is read as "vulnerability detection".
/// Abbreviations listeners already know by their letters (LLM, GPT, API, CVE...) keep their letters.
public struct AbbreviationExpander: Sendable {
    /// Short form -> singular long form.
    public let definitions: [String: String]

    /// Spoken as letters even when the paper defines them.
    static let keepAsLetters: Set<String> = [
        "AI", "API", "CPU", "GPU", "TPU", "GPT", "LLM", "ML", "NLP", "URL", "PDF", "HTML",
        "SQL", "CVE", "CWE", "IDE", "UI", "OS", "US", "UK", "USA", "EU", "IEEE", "ACM", "IT",
        "CI", "QA", "PR", "ID", "IO", "OK",
    ]

    /// Expansions used even when the paper does not define them.
    static let builtIn: [String: String] = [
        "RQ": "research question",
        "SOTA": "state of the art",
    ]

    public init(definitions: [String: String]) {
        self.definitions = definitions
        var rules: [Rule] = []
        // Longest first so "RLAIF" is replaced before any shorter form inside it.
        for (short, long) in definitions.sorted(by: { $0.key.count > $1.key.count }) {
            let escaped = NSRegularExpression.escapedPattern(for: short)
            // Drop "(VD)" / "(LLMs)" entirely: the long form was just spoken.
            if let re = try? NSRegularExpression(pattern: #"\s*\(\s*"# + escaped + #"s?\s*\)"#) {
                rules.append(Rule(regex: re, template: ""))
            }
            guard !Self.keepAsLetters.contains(short) else { continue }
            let plural = Self.pluralize(long)
            if let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])"# + escaped + #"s(?![A-Za-z])"#) {
                rules.append(Rule(regex: re, template: NSRegularExpression.escapedTemplate(for: plural)))
            }
            // "RQ1" -> "research question 1"
            if let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])"# + escaped + #"(?=\d)"#) {
                rules.append(Rule(regex: re, template: NSRegularExpression.escapedTemplate(for: long + " ")))
            }
            if let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9])"# + escaped + #"(?![A-Za-z0-9])"#) {
                rules.append(Rule(regex: re, template: NSRegularExpression.escapedTemplate(for: long)))
            }
        }
        self.rules = rules
    }

    private struct Rule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String
    }
    private let rules: [Rule]

    /// Applies the expansions to raw (not yet normalized) spoken text.
    public func apply(_ text: String) -> String {
        guard !rules.isEmpty, !text.isEmpty else { return text }
        var out = text
        for rule in rules {
            out = rule.regex.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out), withTemplate: rule.template)
        }
        return out
    }

    // MARK: - Collecting definitions

    public static func collect(from paper: Paper) -> AbbreviationExpander {
        var found: [String: String] = [:]
        func scan(_ inlines: [Inline]) {
            var text = ""
            for inline in inlines {
                switch inline {
                case .text(let s, _): text += s
                case .link(let s, _): text += s
                case .crossRef(let display, _): text += display
                case .math(_, let fallback): text += fallback
                default: break   // citations and footnote marks carry no prose
                }
            }
            for (short, long) in definitions(in: text) where found[short] == nil {
                found[short] = long
            }
        }
        for block in paper.blocks {
            switch block.kind {
            case .paragraph(let inlines): scan(inlines)
            case .list(_, let items): items.forEach(scan)
            case .figure(let figure): scan(figure.caption)
            case .table(let table):
                scan(table.caption)
                for row in table.rows { for cell in row { scan(cell.content) } }
            default: break
            }
        }
        for (short, long) in builtIn where found[short] == nil {
            found[short] = long
        }
        return AbbreviationExpander(definitions: found)
    }

    private static let definitionRegex = try! NSRegularExpression(
        pattern: #"\(\s*([A-Za-z][A-Za-z0-9\-]{1,9}?)(s?)\s*\)"#)

    /// "long form (ABBR)" pairs in one passage, using the Schwartz-Hearst matching rule: every letter
    /// of the abbreviation appears in order in the long form, and the first starts a word.
    static func definitions(in text: String) -> [(String, String)] {
        let ns = text as NSString
        var result: [(String, String)] = []
        for match in definitionRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let short = ns.substring(with: match.range(at: 1))
            let isPlural = match.range(at: 2).length > 0
            guard short.filter(\.isUppercase).count >= 2, short.first?.isLetter == true else { continue }
            let before = ns.substring(to: match.range.location)
            let maxWords = min(short.count + 5, short.count * 2)
            let words = before.split(whereSeparator: \.isWhitespace).suffix(maxWords)
            guard !words.isEmpty else { continue }
            let candidate = words.joined(separator: " ")
            guard var long = bestLongForm(short: short, candidate: candidate) else { continue }
            long = long.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:\"'“”‘’("))
            guard long.count > short.count,
                  long.split(separator: " ").count <= 6,
                  long.rangeOfCharacter(from: CharacterSet(charactersIn: "()[]{}=")) == nil else { continue }
            if isPlural { long = singularize(long) }
            result.append((short, lowercasedLeading(long)))
        }
        // Reversed form, common in captions: "SR (security researcher)". Strict: the initials of the
        // words in parentheses must spell the abbreviation.
        for match in reversedRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let short = ns.substring(with: match.range(at: 1))
            let long = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            guard short.filter(\.isUppercase).count >= 2 else { continue }
            let initials = long.split(whereSeparator: { $0 == " " || $0 == "-" }).compactMap(\.first)
            guard String(initials).lowercased() == short.lowercased() else { continue }
            result.append((short, long))
        }
        return result
    }

    private static let reversedRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])([A-Z][A-Za-z]{1,7})\s*\(([a-z][a-z\- ]{2,60})\)"#)

    static func bestLongForm(short: String, candidate: String) -> String? {
        let s = Array(short.lowercased())
        let l = Array(candidate.lowercased())
        let original = Array(candidate)
        guard l.count == original.count else { return nil }
        var si = s.count - 1
        var li = l.count - 1
        while si >= 0 {
            let c = s[si]
            if !(c.isLetter || c.isNumber) { si -= 1; continue }
            while li >= 0 && (l[li] != c || (si == 0 && li > 0 && (l[li - 1].isLetter || l[li - 1].isNumber))) {
                li -= 1
            }
            if li < 0 { return nil }
            li -= 1
            si -= 1
        }
        // Start of the word holding the first matched letter.
        var start = li + 1
        while start > 0 && !l[start - 1].isWhitespace { start -= 1 }
        return String(original[start...])
    }

    /// "Large Language Models" -> "large language models"; keeps acronyms and names with inner
    /// capitals ("GitHub", "AI") as written.
    private static func lowercasedLeading(_ long: String) -> String {
        long.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            let w = String(word)
            let keep = w.range(of: #"[A-Z]{2}|[a-z][A-Z]"#, options: .regularExpression) != nil
            return keep ? w : w.lowercased()
        }.joined(separator: " ")
    }

    static func singularize(_ long: String) -> String {
        guard long.hasSuffix("s"), !long.hasSuffix("ss") else { return long }
        if long.hasSuffix("ies") { return String(long.dropLast(3)) + "y" }
        return String(long.dropLast())
    }

    static func pluralize(_ long: String) -> String {
        if long.hasSuffix("s") || long.hasSuffix("x") || long.hasSuffix("sh") || long.hasSuffix("ch") { return long + "es" }
        if long.hasSuffix("y"), let prev = long.dropLast().last, !"aeiou".contains(prev) {
            return String(long.dropLast()) + "ies"
        }
        return long + "s"
    }
}
