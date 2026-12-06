import Annotations
import PencilKit
import SwiftUI
import UIKit

/// Compact inline card rendered beneath a block when one or more annotations carry typed notes or PencilKit sketches.
struct HandwrittenBlockCard: View {
    let annotations: [Annotation]
    let theme: ReaderTheme
    let onTapAnnotation: (Annotation) -> Void

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let noteItems = annotations.filter(\.hasNoteContent)
        if !noteItems.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(noteItems) { item in
                    Button {
                        onTapAnnotation(item)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(item.kind.color.swatchColor)
                                .frame(width: 3)

                            VStack(alignment: .leading, spacing: 6) {
                                if let note = item.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                                    Text(note)
                                        .font(.caption)
                                        .foregroundStyle(theme.textColor)
                                        .multilineTextAlignment(.leading)
                                }

                                if let drawingData = item.drawingData,
                                   let drawing = try? PKDrawing(data: drawingData),
                                   !drawing.bounds.isEmpty {
                                    let rect = drawing.bounds.insetBy(dx: -8, dy: -8)
                                    let img = drawing.image(from: rect, scale: displayScale)
                                    Image(uiImage: img)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(maxHeight: 72)
                                }

                                if !item.tags.isEmpty {
                                    Text(item.tags.map { "#\($0)" }.joined(separator: " "))
                                        .font(.caption2)
                                        .foregroundStyle(.tint)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "square.and.pencil")
                                .font(.caption2)
                                .foregroundStyle(theme.mutedTextColor)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(theme.secondaryBackgroundColor.opacity(0.7))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(item.kind.color.swatchColor.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Annotation note")
                }
            }
            .padding(.top, 4)
        }
    }
}
