import Annotations
import PaperModel
import SwiftUI
import UIKit

/// Caches resolved excerpt pieces so list rows do not re-resolve anchors on every render.
@MainActor
enum AnnotationExcerptCache {
    private static var cache: [String: [AnnotationExcerptPiece]?] = [:]

    static func pieces(for annotation: Annotation, in paper: Paper?) -> [AnnotationExcerptPiece]? {
        guard let paper else { return nil }
        let key = "\(paper.id)|\(annotation.id)|\(annotation.updatedAt.timeIntervalSince1970)"
        if let hit = cache[key] { return hit }
        let value = AnnotationExcerpt.pieces(for: annotation.anchor, in: paper)
        if cache.count > 400 { cache.removeAll(keepingCapacity: true) }
        cache[key] = .some(value)
        return value
    }
}

/// Shows a highlight excerpt with formulas rendered (display equations as math blocks,
/// inline math inside the sentence) and falls back to plain text when there is no math.
struct AnnotationExcerptView: View {
    let annotation: Annotation
    let paper: Paper?
    var fallbackText: String? = nil
    var font: Font = .subheadline
    var fontSize: CGFloat = 15
    var secondary = false
    var lineLimit: Int = 4

    @Environment(\.colorScheme) private var colorScheme

    private var plain: String { fallbackText ?? annotation.anchor.textQuote.exact }

    private var uiColor: UIColor {
        let base: UIColor = secondary ? .secondaryLabel : .label
        return base.resolvedColor(with: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
    }

    var body: some View {
        if let pieces = AnnotationExcerptCache.pieces(for: annotation, in: paper) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(groups(pieces).enumerated()), id: \.offset) { _, group in
                    switch group {
                    case .line(let parts):
                        inlineText(parts)
                            .font(font)
                            .foregroundStyle(secondary ? Color.secondary : Color.primary)
                            .lineLimit(lineLimit)
                            .multilineTextAlignment(.leading)
                    case .display(let latex, let number):
                        displayMath(latex: latex, number: number)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(plain)
        } else {
            Text(plain)
                .font(font)
                .foregroundStyle(secondary ? Color.secondary : Color.primary)
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
        }
    }

    private enum Group {
        case line([AnnotationExcerptPiece])
        case display(String, String?)
    }

    private func groups(_ pieces: [AnnotationExcerptPiece]) -> [Group] {
        var result: [Group] = []
        var current: [AnnotationExcerptPiece] = []
        for piece in pieces {
            if case .displayMath(let latex, let number) = piece {
                if !current.isEmpty { result.append(.line(current)); current = [] }
                result.append(.display(latex, number))
            } else {
                current.append(piece)
            }
        }
        if !current.isEmpty { result.append(.line(current)) }
        return result
    }

    private func inlineText(_ parts: [AnnotationExcerptPiece]) -> Text {
        var combined = Text("")
        for part in parts {
            switch part {
            case .text(let s):
                combined = Text("\(combined)\(Text(s))")
            case .inlineMath(let latex, let fallback):
                if let rendered = InlineMathCache.render(
                    latex: latex, fontSize: fontSize, textColor: uiColor, highlightColor: nil
                ) {
                    let seg = Text(Image(uiImage: rendered.image)).baselineOffset(-rendered.descent)
                    combined = Text("\(combined)\(seg)")
                } else {
                    combined = Text("\(combined)\(Text(fallback))")
                }
            case .displayMath:
                break
            }
        }
        return combined
    }

    @ViewBuilder
    private func displayMath(latex: String, number: String?) -> some View {
        if InlineMathCache.canParse(latex) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    mathBlock(latex, scale: 1.0)
                    mathBlock(latex, scale: 0.85)
                    mathBlock(latex, scale: 0.7)
                    ScrollView(.horizontal, showsIndicators: false) { mathBlock(latex, scale: 0.85) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let number, !number.isEmpty {
                    Text(number).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            Text(latex)
                .font(.system(size: fontSize * 0.9, design: .monospaced))
                .foregroundStyle(secondary ? Color.secondary : Color.primary)
                .lineLimit(3)
        }
    }

    private func mathBlock(_ latex: String, scale: Double) -> some View {
        SwiftMathDisplayView(latex: latex, fontSize: fontSize * 1.05 * scale, textColor: uiColor)
            .fixedSize()
            .frame(maxHeight: 90, alignment: .leading)
            .clipped()
    }
}
