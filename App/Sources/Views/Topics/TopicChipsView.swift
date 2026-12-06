import PaperModel
import SwiftUI

/// Small topic chips for library cards and the reader header. Shows the last name of each path
/// ("Agentic Testing & Verification"), primary first, with the full path as the accessibility label.
struct TopicChipsView: View {
    let topics: TopicAssignment?
    /// Most chips shown; the rest collapse into "+N".
    var limit: Int = 2
    var onTap: (([String]) -> Void)? = nil

    var body: some View {
        if let topics {
            let shown = Array(topics.paths.prefix(limit))
            let extra = topics.paths.count - shown.count
            HStack(spacing: 6) {
                ForEach(Array(shown.enumerated()), id: \.offset) { index, path in
                    chip(path, isPrimary: index == 0)
                }
                if extra > 0 {
                    Text("+\(extra)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(extra) more topics")
                }
            }
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func chip(_ path: [String], isPrimary: Bool) -> some View {
        let label = Text(path.last ?? "")
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(isPrimary ? Color.accentColor : Color.secondary)
            .background(
                Capsule().fill(isPrimary ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.12))
            )
        if let onTap {
            Button { onTap(path) } label: { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Topic \(TopicIndex.label(path))")
        } else {
            label.accessibilityLabel("Topic \(TopicIndex.label(path))")
        }
    }
}
