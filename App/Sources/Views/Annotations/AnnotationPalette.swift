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

    /// Fill alpha per page theme. Dark pages need a little more opacity to read as a highlight, and the
    /// text keeps its own (light) colour on top, so contrast stays above 4.5:1 on Gray and Black.
    private func fillAlpha(for theme: ReaderTheme) -> Double {
        switch theme {
        case .white, .auto: 0.30
        case .sepia: 0.34
        case .gray: 0.42
        case .black: 0.40
        }
    }

    func highlightFill(for theme: ReaderTheme) -> Color {
        swatchColor.opacity(fillAlpha(for: theme))
    }

    func uiHighlightFill(for theme: ReaderTheme) -> UIColor {
        if theme == .auto {
            let light = uiColor.withAlphaComponent(fillAlpha(for: .white))
            let dark = uiColor.withAlphaComponent(fillAlpha(for: .black))
            return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        }
        return uiColor.withAlphaComponent(fillAlpha(for: theme))
    }

    func underlineColor(for theme: ReaderTheme) -> Color {
        switch theme {
        case .gray, .black: swatchColor.opacity(0.95)
        case .white, .sepia, .auto: swatchColor.opacity(0.85)
        }
    }
}

/// Look of issues the author flagged to fix. Red is not in `AnnotationColor`, so an issue never
/// reads as a highlight; open issues get a double underline and a faint red wash, resolved ones fall back
/// to a thin grey line. System red adapts to every reader theme.
enum IssueStyle {
    static let color = Color.red
    static let uiFill = UIColor.systemRed.withAlphaComponent(0.14)

    static func uiColor(resolved: Bool) -> UIColor {
        resolved ? .systemGray : .systemRed
    }

    static func underlineStyle(resolved: Bool) -> Int {
        resolved
            ? NSUnderlineStyle.single.rawValue
            : NSUnderlineStyle.thick.union(.patternDash).rawValue
    }

    static func tint(resolved: Bool) -> Color {
        resolved ? .secondary : .red
    }
}

/// Compact popover / inline palette for picking a highlight or underline color and adding notes.
struct HighlightColorMenu: View {
    let selectedColor: AnnotationColor
    let isUnderline: Bool
    var showNoteAction: Bool = true
    var showDeleteAction: Bool = false
    /// Non-nil when the annotation is an issue; the menu then shows Resolve / Reopen instead of Mark as Issue.
    var issueStatus: IssueStatus? = nil
    var onMarkIssue: (() -> Void)? = nil
    var onSetIssueStatus: ((IssueStatus) -> Void)? = nil
    var onClearIssue: (() -> Void)? = nil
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

            if let issueStatus {
                HStack(spacing: 14) {
                    if let onSetIssueStatus {
                        Button {
                            onSetIssueStatus(issueStatus == .open ? .resolved : .open)
                        } label: {
                            Label(
                                issueStatus == .open ? "Resolve Issue" : "Reopen Issue",
                                systemImage: issueStatus == .open ? "checkmark.circle" : "arrow.uturn.backward.circle"
                            )
                            .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                    }
                    if let onClearIssue {
                        Button(action: onClearIssue) {
                            Label("Not an Issue", systemImage: "xmark.bubble")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            } else if let onMarkIssue {
                Button(action: onMarkIssue) {
                    Label("Mark as Issue", systemImage: "exclamationmark.bubble")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.borderless)
            }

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
