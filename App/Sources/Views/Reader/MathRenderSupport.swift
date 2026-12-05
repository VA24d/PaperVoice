import SwiftMath
import SwiftUI
import UIKit

@MainActor
enum InlineMathCache {
    struct CachedResult {
        let image: UIImage
        let descent: CGFloat
    }

    private struct CacheKey: Hashable {
        let latex: String
        let fontSize: Int
        let colorHex: String
        let highlighted: Bool
    }

    private static var cache: [CacheKey: CachedResult] = [:]

    static func canParse(_ latex: String) -> Bool {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        return list != nil && error == nil
    }

    static func render(
        latex: String,
        fontSize: CGFloat,
        textColor: UIColor,
        highlightColor: UIColor?
    ) -> CachedResult? {
        let colorKey = textColor.description
        let key = CacheKey(
            latex: latex,
            fontSize: Int(fontSize.rounded()),
            colorHex: colorKey,
            highlighted: highlightColor != nil
        )
        if let existing = cache[key] {
            return existing
        }

        var mathImage = MathImage(
            latex: latex,
            fontSize: fontSize,
            textColor: textColor,
            labelMode: .text,
            textAlignment: .left
        )
        let (error, rendered, layout) = mathImage.asImage()
        guard error == nil, let rendered, let layout else {
            return nil
        }

        let finalImage: UIImage
        if let highlightColor {
            let size = rendered.size
            let renderer = UIGraphicsImageRenderer(size: size)
            finalImage = renderer.image { ctx in
                let rect = CGRect(origin: .zero, size: size)
                highlightColor.setFill()
                UIBezierPath(roundedRect: rect, cornerRadius: 4).fill()
                rendered.draw(in: rect)
            }
        } else {
            finalImage = rendered
        }

        let result = CachedResult(image: finalImage, descent: layout.descent)
        if cache.count > 600 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = result
        return result
    }
}

struct SwiftMathDisplayView: UIViewRepresentable {
    let latex: String
    let fontSize: CGFloat
    let textColor: UIColor

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.labelMode = .display
        label.textAlignment = .left
        label.displayErrorInline = false
        label.backgroundColor = .clear
        label.contentInsets = UIEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    func updateUIView(_ uiView: MTMathUILabel, context: Context) {
        if uiView.latex != latex {
            uiView.latex = latex
        }
        if abs(uiView.fontSize - fontSize) > 0.1 {
            uiView.fontSize = fontSize
        }
        uiView.textColor = textColor
        uiView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MTMathUILabel, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        return CGSize(
            width: max(intrinsic.width, 1),
            height: max(intrinsic.height, fontSize + 12)
        )
    }
}
