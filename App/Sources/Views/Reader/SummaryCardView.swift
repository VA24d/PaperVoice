import SwiftUI

struct SummaryCardView: View {
    let title: String
    let summary: String?
    let isLoading: Bool
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    var isPaperOverview: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: isPaperOverview ? "sparkles" : "text.quote")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)

                Text(title)
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.4)
                    .foregroundStyle(theme.mutedTextColor)

                Spacer()

                if isLoading && summary == nil {
                    ProgressView()
                        .controlSize(.mini)
                }
            }

            if let summary, !summary.isEmpty {
                Text(summary)
                    .font(.system(size: max(14, fontSize * 0.84), design: .default))
                    .lineSpacing(max(3, lineSpacing - 1))
                    .foregroundStyle(theme.textColor.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            } else if isLoading {
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(theme.mutedTextColor.opacity(0.16))
                        .frame(height: 11)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(theme.mutedTextColor.opacity(0.16))
                        .frame(maxWidth: 240, minHeight: 11, maxHeight: 11)
                    if isPaperOverview {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(theme.mutedTextColor.opacity(0.14))
                            .frame(maxWidth: 180, minHeight: 11, maxHeight: 11)
                    }
                }
                .padding(.top, 2)
                .accessibilityLabel("Generating summary")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(theme.secondaryBackgroundColor.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(theme.mutedTextColor.opacity(0.18), lineWidth: 1)
        )
    }
}
