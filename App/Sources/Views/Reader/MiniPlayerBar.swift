import SwiftUI

struct MiniPlayerBar: View {
    @Bindable var playback: PlaybackController

    private let speedPresets: [Double] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5]

    var body: some View {
        VStack(spacing: 8) {
            ProgressView(value: playback.progressFraction)
                .tint(.accentColor)
                .progressViewStyle(.linear)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playback.currentSectionTitle ?? playback.paper?.title ?? "Ready")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)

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

                Spacer(minLength: 4)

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
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Section navigation")

                Button {
                    playback.previousSentence()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.body)
                        .frame(width: 32, height: 32)
                }
                .disabled(playback.utterances.isEmpty)
                .accessibilityLabel("Previous sentence")

                Button {
                    playback.togglePlayPause()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34))
                        .symbolRenderingMode(.hierarchical)
                }
                .disabled(playback.utterances.isEmpty || playback.isBuildingScript)
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

                Button {
                    playback.nextSentence()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.body)
                        .frame(width: 32, height: 32)
                }
                .disabled(playback.utterances.isEmpty)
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
                }
                .accessibilityLabel("Playback speed")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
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
