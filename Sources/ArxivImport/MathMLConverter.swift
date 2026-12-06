import Foundation
import SwiftSoup

/// Converts LaTeXML `<math>` elements into `(latex, fallbackText)` pairs.
public enum MathMLConverter {
    private static let subscriptMap: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ",
        "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ",
        "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ",
        "v": "ᵥ", "x": "ₓ"
    ]

    private static let superscriptMap: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "i": "ⁱ", "n": "ⁿ", "†": "†", "∗": "*"
    ]

    private static let combiningAccents: [String: String] = [
        "^": "\u{0302}", "\u{02C6}": "\u{0302}",
        "¯": "\u{0304}", "−": "\u{0304}", "-": "\u{0304}", "_": "\u{0304}",
        "~": "\u{0303}", "\u{02DC}": "\u{0303}",
        ".": "\u{0307}", "˙": "\u{0307}",
        "→": "\u{20D7}", "⃗": "\u{20D7}"
    ]

    /// Extracts LaTeX from `alttext` (or TeX `<annotation>`) and renders MathML presentation children to readable Unicode.
    public static func convert(_ mathElement: Element) -> (latex: String?, fallbackText: String) {
        let latex = extractLatex(from: mathElement)
        let rendered = renderChildren(of: mathElement)
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{2061}", with: "")
            .replacingOccurrences(of: "\u{2062}", with: "")
            .replacingOccurrences(of: "\u{2063}", with: "")
            .replacingOccurrences(of: "\u{2064}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2011}", with: "-")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let fallback = rendered.isEmpty ? (latex ?? "") : rendered
        return (latex, fallback)
    }

    private static func extractLatex(from mathElement: Element) -> String? {
        if let alt = try? mathElement.attr("alttext") {
            let cleaned = stripDollarDelimiters(alt.trimmingCharacters(in: .whitespacesAndNewlines))
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        if let annotation = (try? mathElement.select("annotation[encoding='application/x-tex']"))?.first() {
            let tex = ((try? annotation.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = stripDollarDelimiters(tex)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return nil
    }

    private static func stripDollarDelimiters(_ s: String) -> String {
        var result = s
        if result.hasPrefix("$$") && result.hasSuffix("$$") && result.count >= 4 {
            result = String(result.dropFirst(2).dropLast(2))
        } else if result.hasPrefix("$") && result.hasSuffix("$") && result.count >= 2 {
            result = String(result.dropFirst().dropLast())
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func renderNode(_ node: Node) -> String {
        if let textNode = node as? TextNode {
            return textNode.getWholeText()
        }
        guard let el = node as? Element else { return "" }
        let tag = el.tagName().lowercased()

        switch tag {
        case "annotation", "annotation-xml", "mphantom":
            return ""
        case "semantics", "math", "mrow", "mstyle", "mpadded", "menclose":
            return renderChildren(of: el)
        case "mi", "mn", "mtext", "ms":
            return normalizeTokenText((try? el.text()) ?? "")
        case "mo":
            let op = normalizeTokenText((try? el.text()) ?? "")
            return spacedOperator(op)
        case "mspace":
            return " "
        case "mfrac":
            let args = visibleElementChildren(of: el)
            guard args.count >= 2 else { return renderChildren(of: el) }
            let num = wrapIfCompound(renderNode(args[0]))
            let den = wrapIfCompound(renderNode(args[1]))
            return "\(num)/\(den)"
        case "msqrt":
            let inner = renderChildren(of: el).trimmingCharacters(in: .whitespaces)
            return inner.count <= 1 ? "√\(inner)" : "√(\(inner))"
        case "mroot":
            let args = visibleElementChildren(of: el)
            guard args.count >= 2 else { return renderChildren(of: el) }
            let base = renderNode(args[0]).trimmingCharacters(in: .whitespaces)
            let idx = renderNode(args[1]).trimmingCharacters(in: .whitespaces)
            let supIdx = toUnicodeSuperscript(idx) ?? "^(\(idx))"
            return base.count <= 1 ? "\(supIdx)√\(base)" : "\(supIdx)√(\(base))"
        case "msub":
            let args = visibleElementChildren(of: el)
            guard args.count >= 2 else { return renderChildren(of: el) }
            return renderNode(args[0]) + formatSubscript(renderNode(args[1]))
        case "msup":
            let args = visibleElementChildren(of: el)
            guard args.count >= 2 else { return renderChildren(of: el) }
            return renderNode(args[0]) + formatSuperscript(renderNode(args[1]))
        case "msubsup":
            let args = visibleElementChildren(of: el)
            guard args.count >= 3 else { return renderChildren(of: el) }
            let base = renderNode(args[0])
            let sub = formatSubscript(renderNode(args[1]))
            let sup = formatSuperscript(renderNode(args[2]))
            return "\(base)\(sub)\(sup)"
        case "munder":
            let args = visibleElementChildren(of: el)
            guard args.count >= 2 else { return renderChildren(of: el) }
            let base = renderNode(args[0])
            let under = renderNode(args[1]).trimmingCharacters(in: .whitespaces)
            return "\(base)\(formatSubscript(under))"
        case "mover":
            let args = visibleElementChildren(of: el)
            guard args.count >= 2 else { return renderChildren(of: el) }
            let base = renderNode(args[0])
            let over = renderNode(args[1]).trimmingCharacters(in: .whitespaces)
            if base.count == 1, let accent = combiningAccents[over] {
                return "\(base)\(accent)"
            }
            return "\(base)\(formatSuperscript(over))"
        case "munderover":
            let args = visibleElementChildren(of: el)
            guard args.count >= 3 else { return renderChildren(of: el) }
            let base = renderNode(args[0])
            let under = renderNode(args[1]).trimmingCharacters(in: .whitespaces)
            let over = renderNode(args[2]).trimmingCharacters(in: .whitespaces)
            return "\(base)\(formatSubscript(under))\(formatSuperscript(over))"
        case "mfenced":
            let open = ((try? el.attr("open")).flatMap { $0.isEmpty ? nil : $0 }) ?? "("
            let close = ((try? el.attr("close")).flatMap { $0.isEmpty ? nil : $0 }) ?? ")"
            let sep = ((try? el.attr("separators")).flatMap { $0.isEmpty ? nil : $0 }) ?? ","
            let parts = visibleElementChildren(of: el).map { renderNode($0) }
            let sepStr = sep.first.map { String($0) + " " } ?? ", "
            return "\(open)\(parts.joined(separator: sepStr))\(close)"
        case "mtable":
            let rows = visibleElementChildren(of: el).map { renderNode($0) }
            return rows.joined(separator: "; ")
        case "mtr", "mlabeledtr":
            let cells = visibleElementChildren(of: el).map { renderNode($0) }
            return cells.joined(separator: ", ")
        case "mtd":
            return renderChildren(of: el)
        default:
            return renderChildren(of: el)
        }
    }

    private static func renderChildren(of element: Element) -> String {
        element.getChildNodes().map { renderNode($0) }.joined()
    }

    private static func visibleElementChildren(of element: Element) -> [Element] {
        element.children().array().filter {
            let tag = $0.tagName().lowercased()
            return tag != "annotation" && tag != "annotation-xml" && tag != "mphantom"
        }
    }

    private static func normalizeTokenText(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{2061}", with: "")
            .replacingOccurrences(of: "\u{2062}", with: "")
            .replacingOccurrences(of: "\u{2063}", with: "")
            .replacingOccurrences(of: "\u{2064}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{2011}", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func spacedOperator(_ op: String) -> String {
        switch op {
        case "=", "<", ">", "≤", "≥", "≠", "≈", "≡", "+", "−", "±", "×", "÷", "∈", "∉", "⊂", "⊆", "∩", "∪", "→", "↦", "⇒", "⇔", "∣":
            return " \(op) "
        case ",", ";", ":":
            return "\(op) "
        default:
            return op
        }
    }

    private static func wrapIfCompound(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        if trimmed.contains(" ") || trimmed.contains("+") || trimmed.contains("−") || trimmed.contains("/") {
            return "(\(trimmed))"
        }
        return trimmed
    }

    private static func formatSubscript(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        if let mapped = toUnicodeSubscript(trimmed) {
            return mapped
        }
        return trimmed.count == 1 ? "_\(trimmed)" : "_(\(trimmed))"
    }

    private static func formatSuperscript(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        if let mapped = toUnicodeSuperscript(trimmed) {
            return mapped
        }
        return trimmed.count == 1 ? "^\(trimmed)" : "^(\(trimmed))"
    }

    private static func toUnicodeSubscript(_ s: String) -> String? {
        let compact = s.replacingOccurrences(of: " ", with: "")
        guard !compact.isEmpty else { return nil }
        var out = ""
        for ch in compact {
            guard let mapped = subscriptMap[ch] else { return nil }
            out.append(mapped)
        }
        return out
    }

    private static func toUnicodeSuperscript(_ s: String) -> String? {
        let compact = s.replacingOccurrences(of: " ", with: "")
        guard !compact.isEmpty else { return nil }
        var out = ""
        for ch in compact {
            guard let mapped = superscriptMap[ch] else { return nil }
            out.append(mapped)
        }
        return out
    }
}
