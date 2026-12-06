import Annotations
import SwiftUI
import UIKit

extension AnnotationColor {
    var swatchColor: Color {
        switch self {
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .pink: .pink
        case .purple: .purple
        }
    }

    var uiColor: UIColor {
        switch self {
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .pink: .systemPink
        case .purple: .systemPurple
        }
    }

    func highlightFill(for theme: ReaderTheme) -> Color {
        let alpha: Double = (theme == .dark) ? 0.34 : 0.28
        return swatchColor.opacity(alpha)
    }

    func uiHighlightFill(for theme: ReaderTheme) -> UIColor {
        let alpha: CGFloat = (theme == .dark) ? 0.36 : 0.30
        return uiColor.withAlphaComponent(alpha)
    }

    func underlineColor(for theme: ReaderTheme) -> Color {
        switch theme {
        case .dark: swatchColor.opacity(0.95)
        case .light, .sepia: swatchColor.opacity(0.85)
        }
    }
}

/// Compact popover / inline palette for picking a highlight or underline color and adding notes.
struct HighlightColorMenu: View {
    let selectedColor: AnnotationColor
    let isUnderline: Bool
    var showNoteAction: Bool = true
    var showDeleteAction: Bool = false
    let onSelectKind: (AnnotationKind) -> Void
    var onAddNote: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ForEach(AnnotationColor.allCases) { color in
                    let isSelected = color == selectedColor
                    Button {
                        onSelectKind(isUnderline ? .underline(color) : .highlight(color))
                    } label: {
                        Circle()
                            .fill(color.swatchColor)
                            .frame(width: 26, height: 26)
                            .overlay(
                                Circle()
                                    .strokeBorder(.primary.opacity(isSelected ? 0.85 : 0.15), lineWidth: isSelected ? 2.5 : 1)
                            )
                            .scaleEffect(isSelected ? 1.1 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(color.displayName) \(isUnderline ? "underline" : "highlight")")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            Divider()

            HStack(spacing: 14) {
                Button {
                    onSelectKind(isUnderline ? .highlight(selectedColor) : .underline(selectedColor))
                } label: {
                    Label(
                        isUnderline ? "Highlight" : "Underline",
                        systemImage: isUnderline ? "highlighter" : "underline"
                    )
                    .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)

                if showNoteAction, let onAddNote {
                    Button(action: onAddNote) {
                        Label("Note", systemImage: "square.and.pencil")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                }

                if showDeleteAction, let onDelete {
                    Spacer(minLength: 4)
                    Button(role: .destructive, action: onDelete) {
                        Label("Remove", systemImage: "trash")
                            .labelStyle(.iconOnly)
                            .font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove highlight")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
