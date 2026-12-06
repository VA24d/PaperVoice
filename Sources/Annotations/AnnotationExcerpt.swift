import Foundation
import PaperModel

/// A highlight excerpt split into plain text and math pieces, so views can render
/// formulas instead of showing raw LaTeX.
public enum AnnotationExcerptPiece: Sendable, Equatable {
    case text(String)
    case inlineMath(latex: String, fallback: String)
    case displayMath(latex: String, number: String?)
}

public enum AnnotationExcerpt {
    /// Returns pieces for the anchor, or nil when the excerpt has no math, cannot be resolved,
    /// or touches tables/code (callers keep their existing plain presentation).
    public static func pieces(for anchor: AnnotationAnchor, in paper: Paper) -> [AnnotationExcerptPiece]? {
        let ordered = paper.inReadingOrder()
        let segments = anchor.resolvedSegments(in: ordered)
        guard !segments.isEmpty else { return nil }

        var b = Builder()
        var hasMath = false

        for (n, seg) in segments.enumerated() {
            guard ordered.blocks.indices.contains(seg.blockIndex) else { return nil }
            let block = ordered.blocks[seg.blockIndex]
            if n > 0 { b.appendText(" ") }

            if case .equation(let eq) = block.kind {
                if let latex = eq.latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
                    b.pieces.append(.displayMath(latex: latex, number: eq.number))
                    hasMath = true
                } else {
                    b.appendText(eq.rawText ?? "")
                }
                continue
            }

            switch seg.coverage {
            case .tableRegion:
                return nil
            case .wholeBlock:
                switch block.kind {
                case .paragraph(let inl), .reference(_, let inl):
                    hasMath = b.slice(inl, nil) || hasMath
                case .figure(let f):
                    hasMath = b.slice(f.caption, nil) || hasMath
                case .heading(_, let number, let text):
                    b.appendText([number, text].compactMap { $0 }.joined(separator: " "))
                default:
                    return nil
                }
            case .textRange(let item, let row, let column, let sInl, let sOff, let eInl, let eOff):
                let inlines: [Inline]
                switch block.kind {
                case .paragraph(let inl), .reference(_, let inl): inlines = inl
                case .list(_, let items):
                    guard let item, items.indices.contains(item) else { return nil }
                    inlines = items[item]
                case .figure(let f): inlines = f.caption
                case .table(let t):
                    if let row, let column {
                        guard let slot = TableGrid(table: t).slot(atGridRow: row, column: column) else { return nil }
                        inlines = slot.cell.content
                    } else {
                        inlines = t.caption
                    }
                case .heading(_, let number, let text):
                    inlines = [.text([number, text].compactMap { $0 }.joined(separator: " "))]
                default:
                    return nil
                }
                hasMath = b.slice(inlines, (sInl, sOff, eInl, eOff)) || hasMath
            }
        }
        return hasMath ? b.pieces : nil
    }

    private struct Builder {
        var pieces: [AnnotationExcerptPiece] = []

        mutating func appendText(_ s: String) {
            guard !s.isEmpty else { return }
            if case .text(let prev)? = pieces.last {
                pieces[pieces.count - 1] = .text(prev + s)
            } else {
                pieces.append(.text(s))
            }
        }

        /// Appends the sliced inlines; returns true when a math inline was emitted.
        mutating func slice(_ inlines: [Inline], _ range: (Int, Int, Int, Int)?) -> Bool {
            guard !inlines.isEmpty else { return false }
            let (sInl, sOff, eInl, eOff) = range ?? (0, 0, inlines.count - 1, inlines[inlines.count - 1].displayText.count)
            let s = max(0, min(sInl, inlines.count - 1))
            let e = max(s, min(eInl, inlines.count - 1))
            var emitted = false
            for idx in s...e {
                let chars = Array(inlines[idx].displayText)
                let lo = idx == s ? max(0, min(sOff, chars.count)) : 0
                let hi = idx == e ? max(lo, min(eOff, chars.count)) : chars.count
                guard lo < hi else { continue }
                if case .math(let latex, let fallback) = inlines[idx],
                   let latex = latex?.trimmingCharacters(in: .whitespacesAndNewlines), !latex.isEmpty {
                    pieces.append(.inlineMath(latex: latex, fallback: fallback))
                    emitted = true
                } else {
                    appendText(String(chars[lo..<hi]))
                }
            }
            return emitted
        }
    }
}
