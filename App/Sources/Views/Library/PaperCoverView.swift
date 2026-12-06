import PaperModel
import SwiftUI

struct PaperCoverArtView: View {
    let paper: Paper
    let entry: CoverEntry
    var cornerRadius: CGFloat = 9
    var isPlaying: Bool = false
    var showShadow: Bool = true
    var fixedAspect: Bool = true

    @Environment(\.colorScheme) private var colorScheme

    private var targetAspect: CGFloat {
        paper.source == .epub ? 0.72 : 0.74
    }

    var body: some View {
        Group {
            if fixedAspect {
                Color.clear
                    .aspectRatio(targetAspect, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        coverContent
                    }
            } else {
                coverContent
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var coverContent: some View {
        if let image = entry.coverImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.09),
                            lineWidth: 0.75
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if isPlaying {
                        playingBadge
                    }
                }
                .shadow(
                    color: showShadow ? .black.opacity(colorScheme == .dark ? 0.45 : 0.14) : .clear,
                    radius: showShadow ? 8 : 0,
                    x: 0,
                    y: showShadow ? 4 : 0
                )
        } else {
            typographicFallbackCover
                .aspectRatio(targetAspect, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.14 : 0.22),
                            lineWidth: 0.75
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if isPlaying {
                        playingBadge
                    }
                }
                .shadow(
                    color: showShadow ? .black.opacity(colorScheme == .dark ? 0.45 : 0.15) : .clear,
                    radius: showShadow ? 8 : 0,
                    x: 0,
                    y: showShadow ? 4 : 0
                )
        }
    }

    private var playingBadge: some View {
        Image(systemName: "waveform")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.accentColor))
            .padding(6)
    }

    private var typographicFallbackCover: some View {
        let palette = fallbackPalette(for: paper)
        return ZStack(alignment: .leading) {
            LinearGradient(
                colors: [palette.top, palette.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Subtle book spine edge
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.20), .black.opacity(0.18)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(width: 6)

            VStack(alignment: .leading, spacing: 6) {
                Text(paper.source.badgeLabel.uppercased())
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.75))

                Text(paper.title)
                    .font(.system(size: 13, weight: .semibold, design: .serif))
                    .foregroundStyle(.white)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 4)

                if let firstAuthor = paper.authors.first, !firstAuthor.isEmpty {
                    Text(firstAuthor)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 12)
        }
    }

    private func fallbackPalette(for paper: Paper) -> (top: Color, bottom: Color) {
        if let dominant = entry.dominantColor {
            let base = Color(
                red: min(0.55, dominant.red * 0.72),
                green: min(0.55, dominant.green * 0.72),
                blue: min(0.55, dominant.blue * 0.72)
            )
            return (base.opacity(0.95), base)
        }

        let palettes: [(Color, Color)] = [
            (Color(red: 0.16, green: 0.27, blue: 0.44), Color(red: 0.10, green: 0.17, blue: 0.30)),
            (Color(red: 0.24, green: 0.32, blue: 0.28), Color(red: 0.14, green: 0.21, blue: 0.18)),
            (Color(red: 0.36, green: 0.22, blue: 0.24), Color(red: 0.23, green: 0.13, blue: 0.15)),
            (Color(red: 0.27, green: 0.24, blue: 0.39), Color(red: 0.17, green: 0.15, blue: 0.27)),
            (Color(red: 0.20, green: 0.30, blue: 0.35), Color(red: 0.12, green: 0.19, blue: 0.24))
        ]
        let hash = paper.id.uuidString.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        let idx = abs(hash) % palettes.count
        return palettes[idx]
    }
}

struct SourceBadgeView: View {
    let source: ImportSource
    var compact: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 3) {
            if !compact {
                Image(systemName: source.badgeSystemImage)
                    .font(.system(size: 9, weight: .semibold))
            }
            Text(source.badgeLabel)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, compact ? 6 : 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule().fill(source.badgeBackgroundColor(for: colorScheme))
        )
        .foregroundStyle(source.badgeForegroundColor(for: colorScheme))
    }
}

extension ImportSource {
    var badgeLabel: String {
        switch self {
        case .arxivHTML: "arXiv"
        case .pdfOnDevice: "PDF"
        case .epub: "EPUB"
        }
    }

    var badgeSystemImage: String {
        switch self {
        case .arxivHTML: "doc.text.magnifyingglass"
        case .pdfOnDevice: "doc.richtext"
        case .epub: "book.closed"
        }
    }

    var badgeColor: Color {
        switch self {
        case .arxivHTML: .accentColor
        case .pdfOnDevice: .orange
        case .epub: .teal
        }
    }

    func badgeForegroundColor(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .arxivHTML:
            return .accentColor
        case .pdfOnDevice:
            return colorScheme == .dark ? .orange : Color(red: 0.72, green: 0.34, blue: 0.0)
        case .epub:
            return colorScheme == .dark ? .teal : Color(red: 0.0, green: 0.44, blue: 0.47)
        }
    }

    func badgeBackgroundColor(for colorScheme: ColorScheme) -> Color {
        badgeColor.opacity(colorScheme == .dark ? 0.20 : 0.14)
    }
}
