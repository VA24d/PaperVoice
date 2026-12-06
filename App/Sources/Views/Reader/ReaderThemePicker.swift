import SwiftUI

/// Apple Books-style row of page-colour circles: Auto, White, Sepia, Gray, Black.
struct ReaderThemePicker: View {
    @Binding var selection: ReaderTheme
    var showsLabels: Bool = true
    /// When set, shows the Dim Light toggle and its footer under the swatches.
    var dimLight: Binding<Bool>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            swatches
            if let dimLight {
                Toggle("Dim Light", isOn: dimLight)
                    .font(.subheadline)
                Text("True Tone and the light sensor are handled by iOS; Dim Light follows your screen brightness.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(ReaderTheme.allCases) { theme in
                Button {
                    selection = theme
                } label: {
                    VStack(spacing: 6) {
                        swatch(for: theme)
                        if showsLabels {
                            Text(theme.displayName)
                                .font(.caption2)
                                .foregroundStyle(selection == theme ? .primary : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.displayName)
                .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
    }

    private func swatch(for theme: ReaderTheme) -> some View {
        let isSelected = selection == theme
        return ZStack {
            if theme == .auto {
                // Left half white page, right half black page: follows the system appearance.
                HStack(spacing: 0) {
                    Color.white
                    Color.black
                }
                .clipShape(Circle())
                Text("Aa")
                    .font(.system(size: 15, weight: .semibold, design: .serif))
                    .foregroundStyle(.gray)
                    .blendMode(.difference)
            } else {
                Circle().fill(theme.backgroundColor)
                Text("Aa")
                    .font(.system(size: 15, weight: .semibold, design: .serif))
                    .foregroundStyle(theme.textColor)
            }
        }
        .frame(width: 40, height: 40)
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
        .padding(3)
        .overlay(
            Circle()
                .strokeBorder(Color.accentColor, lineWidth: isSelected ? 2.5 : 0)
        )
    }
}
