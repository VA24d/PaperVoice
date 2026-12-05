import PaperModel
import SwiftUI
import UIKit

struct EquationView: View {
    let equation: Equation
    let paperDirectory: URL
    let isActive: Bool
    let theme: ReaderTheme
    let fontSize: Double

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // Shrink wide equations to fit the column (down to 72%); scroll only beyond that.
            ViewThatFits(in: .horizontal) {
                equationContent(scale: 1.0).padding(.vertical, 6)
                equationContent(scale: 0.86).padding(.vertical, 6)
                equationContent(scale: 0.72).padding(.vertical, 6)
                ScrollView(.horizontal, showsIndicators: false) {
                    equationContent(scale: 0.72).padding(.vertical, 6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let number = equation.number, !number.isEmpty {
                Text(number)
                    .font(.system(size: max(14, fontSize * 0.85), design: .serif))
                    .foregroundStyle(theme.mutedTextColor)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isActive ? theme.blockHighlightBackgroundColor : theme.secondaryBackgroundColor.opacity(0.45))
        )
    }

    @ViewBuilder
    private func equationContent(scale: Double) -> some View {
        if let latex = equation.latex,
           !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           InlineMathCache.canParse(latex) {
            SwiftMathDisplayView(
                latex: latex,
                fontSize: CGFloat(fontSize * 1.05 * scale),
                textColor: theme.uiTextColor
            )
            .fixedSize()
        } else if let imagePath = equation.imagePath,
                  let image = loadLocalImage(relativePath: imagePath) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 90)
        } else if let raw = equation.rawText, !raw.isEmpty {
            Text(raw)
                .font(.system(size: fontSize * 0.9, design: .monospaced))
                .foregroundStyle(theme.textColor)
        } else if let latex = equation.latex, !latex.isEmpty {
            Text(latex)
                .font(.system(size: fontSize * 0.9, design: .monospaced))
                .foregroundStyle(theme.textColor)
        }
    }

    private func loadLocalImage(relativePath: String) -> UIImage? {
        let url = paperDirectory.appendingPathComponent(relativePath)
        return UIImage(contentsOfFile: url.path)
    }
}
