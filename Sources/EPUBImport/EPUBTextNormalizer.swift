import Foundation

enum EPUBTextNormalizer {
    /// Collapses HTML whitespace (` `, `\t`, `\n`, `\r`, `\u{00A0}`) to single spaces and strips
    /// invisible formatting characters (`\u{200B}`, `\u{2061}`-`\u{2064}`), converting `\u{2011}` to `-`.
    /// Avoids regex overhead on large books.
    static func normalizeRawTextNode(_ s: String) -> String {
        if s.isEmpty { return "" }

        var needsWork = false
        var prevSpace = false
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x200B || (v >= 0x2061 && v <= 0x2064) || v == 0x2011 || v == 0x00A0 || v == 0x09 || v == 0x0A || v == 0x0D {
                needsWork = true
                break
            }
            if v == 0x20 {
                if prevSpace {
                    needsWork = true
                    break
                }
                prevSpace = true
            } else {
                prevSpace = false
            }
        }
        if !needsWork {
            return s
        }

        var out = String()
        out.reserveCapacity(s.count)
        var lastWasSpace = false

        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v == 0x200B || (v >= 0x2061 && v <= 0x2064) {
                continue
            }
            if v == 0x2011 {
                out.append("-")
                lastWasSpace = false
                continue
            }
            if v == 0x20 || v == 0x09 || v == 0x0A || v == 0x0D || v == 0x00A0 || scalar.properties.isWhitespace {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            out.unicodeScalars.append(scalar)
            lastWasSpace = false
        }
        return out
    }

    static func normalizeDisplayText(_ s: String) -> String {
        normalizeRawTextNode(s).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
