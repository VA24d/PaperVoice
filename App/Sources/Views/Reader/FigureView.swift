import PaperModel
import SwiftUI
import UIKit

struct FigureView: View {
    let figure: Figure
    let paperDirectory: URL
    let activeUtterance: Utterance?
    let isBlockActive: Bool
    let theme: ReaderTheme
    let fontSize: Double
    let lineSpacing: Double
    let footnotesByID: [String: Footnote]
    let onOpenCrossRef: (String) -> Void

    @State private var zoomedImage: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !figure.imagePaths.isEmpty {
                VStack(spacing: 8) {
                    ForEach(figure.imagePaths, id: \.self) { relativePath in
                        let url = paperDirectory.appendingPathComponent(relativePath)
                        if let uiImage = UIImage(contentsOfFile: url.path) {
                            Button {
                                zoomedImage = uiImage
                            } label: {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Inspect figure")
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if let label = figure.label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: max(14, fontSize * 0.85), weight: .semibold))
                        .foregroundStyle(theme.mutedTextColor)
                }

                if !figure.caption.isEmpty {
                    ParagraphView(
                        inlines: figure.caption,
                        activeUtterance: activeUtterance,
                        isBlockActive: isBlockActive,
                        theme: theme,
                        fontSize: max(14, fontSize * 0.88),
                        lineSpacing: max(2, lineSpacing - 2),
                        footnotesByID: footnotesByID,
                        onOpenCrossRef: onOpenCrossRef
                    )
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isBlockActive ? theme.blockHighlightBackgroundColor : theme.secondaryBackgroundColor.opacity(0.35))
        )
        .fullScreenCover(item: zoomItemBinding) { item in
            ZoomableImageViewer(image: item.image) {
                zoomedImage = nil
            }
        }
    }

    private var zoomItemBinding: Binding<ZoomImageItem?> {
        Binding(
            get: { zoomedImage.map { ZoomImageItem(image: $0) } },
            set: { if $0 == nil { zoomedImage = nil } }
        )
    }
}

private struct ZoomImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct ZoomableImageViewer: View {
    let image: UIImage
    let onDismiss: () -> Void

    @State private var scale: CGFloat = 1.0
    @State private var steadyScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var steadyOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                scale = min(max(steadyScale * value.magnification, 1.0), 6.0)
                            }
                            .onEnded { _ in
                                steadyScale = scale
                                if scale <= 1.01 {
                                    withAnimation(.spring) {
                                        scale = 1.0
                                        steadyScale = 1.0
                                        offset = .zero
                                        steadyOffset = .zero
                                    }
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1.01 else { return }
                                offset = CGSize(
                                    width: steadyOffset.width + value.translation.width,
                                    height: steadyOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                steadyOffset = offset
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring) {
                            if scale > 1.1 {
                                scale = 1.0
                                steadyScale = 1.0
                                offset = .zero
                                steadyOffset = .zero
                            } else {
                                scale = 2.5
                                steadyScale = 2.5
                            }
                        }
                    }
            }
            .background(Color.black.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onDismiss)
                        .tint(.white)
                }
            }
        }
    }
}
