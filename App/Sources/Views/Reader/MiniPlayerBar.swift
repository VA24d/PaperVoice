import SwiftUI

struct MiniPlayerBar: View {
    @Bindable var playback: PlaybackController

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .title) private var playButtonSize: CGFloat = 34

    private let speedPresets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5]

    var body: some View {
        VStack(spacing: 8) {
            ProgressView(value: playback.progressFraction)
                .tint(.accentColor)
                .progressViewStyle(.linear)
                .accessibilityLabel("Playback progress")
                .accessibilityValue("\(Int((playback.progressFraction * 100).rounded())) percent")

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    statusText
                    controlsRow
                }
            } else {
                HStack(spacing: 8) {
                    statusText
                    Spacer(minLength: 4)
                    controlsRow
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .frame(maxWidth: horizontalSizeClass == .regular ? 680 : .infinity)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private var statusText: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(playback.currentSectionTitle ?? playback.paper?.title ?? "Ready")
                .font(.caption.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

            HStack(spacing: 6) {
                if playback.isBuildingScript {
                    Text("Preparing speech...")
                } else if playback.utterances.isEmpty {
                    Text("No speakable text")
                } else {
                    Text("\(playback.currentUtteranceIndex + 1) / \(playback.utterances.count)")
                        .monospacedDigit()
                }
                if playback.isSynthesizing {
                    ProgressView()
                        .controlSize(.mini)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private var controlsRow: some View {
        HStack(spacing: 2) {
            Menu {
                Button("Previous Section", systemImage: "backward.end") {
                    playback.previousSection()
                }
                Button("Next Section", systemImage: "forward.end") {
                    playback.nextSection()
                }
            } label: {
                Image(systemName: "list.bullet.below.rectangle")
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .hoverEffect(.highlight)
            .accessibilityLabel("Section navigation")

            Button {
                playback.previousSentence()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(playback.utterances.isEmpty)
            .hoverEffect(.highlight)
            .accessibilityLabel("Previous sentence")

            Button {
                playback.togglePlayPause()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: min(playButtonSize, 42)))
                    .symbolRenderingMode(.hierarchical)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .disabled(playback.utterances.isEmpty || playback.isBuildingScript)
            .hoverEffect(.highlight)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

            Button {
                playback.nextSentence()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.body)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(playback.utterances.isEmpty)
            .hoverEffect(.highlight)
            .accessibilityLabel("Next sentence")

            Menu {
                ForEach(speedPresets, id: \.self) { rate in
                    Button {
                        playback.speed = rate
                    } label: {
                        HStack {
                            Text(formatSpeed(rate))
                            if abs(playback.speed - rate) < 0.01 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(formatSpeed(playback.speed))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.secondary.opacity(0.16)))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .hoverEffect(.highlight)
            .accessibilityLabel("Playback speed")
            .accessibilityValue(formatSpeed(playback.speed))
        }
    }

    private func formatSpeed(_ value: Double) -> String {
        if value.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.0fx", value)
        } else if (value * 10).truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "%.1fx", value)
        } else {
            return String(format: "%.2fx", value)
        }
    }
}
