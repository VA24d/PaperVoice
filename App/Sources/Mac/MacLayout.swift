import SwiftUI

#if targetEnvironment(macCatalyst)
private struct MacDoubleClickOpenModifier: ViewModifier {
    let paperID: UUID
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            TapGesture(count: 2).onEnded { openWindow(id: "paper-reader", value: paperID) }
        )
    }
}
#endif

// Shared Mac Catalyst spacing. Every modifier is a no-op on iPhone and iPad, so call sites need no #if.
extension View {
    /// Form root on the Mac: grouped style, taller rows, content centered at a readable width.
    @ViewBuilder
    func macFormLayout(maxWidth: CGFloat = 680) -> some View {
        #if targetEnvironment(macCatalyst)
        self
            .formStyle(.grouped)
            .environment(\.defaultMinListRowHeight, 34)
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
            .background(Color(.systemGroupedBackground))
        #else
        self
        #endif
    }

    /// List root on the Mac: taller rows; pass `maxWidth` for lists that fill a sheet or whole window.
    @ViewBuilder
    func macListLayout(maxWidth: CGFloat? = nil) -> some View {
        #if targetEnvironment(macCatalyst)
        if let maxWidth {
            self
                .environment(\.defaultMinListRowHeight, 36)
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            self.environment(\.defaultMinListRowHeight, 36)
        }
        #else
        self
        #endif
    }

    /// Vertical breathing room for custom multi-line rows (title, progress, caption).
    @ViewBuilder
    func macRowPadding(_ amount: CGFloat = 7) -> some View {
        #if targetEnvironment(macCatalyst)
        self.padding(.vertical, amount)
        #else
        self
        #endif
    }

    /// Mac: double-click opens the paper in its own window. Single clicks are untouched (no added delay).
    @ViewBuilder
    func macOpenInWindowOnDoubleClick(_ paperID: UUID?) -> some View {
        #if targetEnvironment(macCatalyst)
        if let paperID {
            modifier(MacDoubleClickOpenModifier(paperID: paperID))
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Mac: tints the content only, so toolbar buttons (attached after this) stay plain instead of accent-filled.
    /// Elsewhere it is a no-op and the caller applies the tint to the whole view.
    @ViewBuilder
    func macContentTint(_ color: Color) -> some View {
        #if targetEnvironment(macCatalyst)
        self.tint(color)
        #else
        self
        #endif
    }

    /// Sensible fixed size for a sheet on the Mac, where sheets would otherwise open at a cramped default.
    @ViewBuilder
    func macSheetFrame(minWidth: CGFloat = 520, minHeight: CGFloat = 480, idealWidth: CGFloat? = nil, idealHeight: CGFloat? = nil) -> some View {
        #if targetEnvironment(macCatalyst)
        self.frame(minWidth: minWidth, idealWidth: idealWidth, minHeight: minHeight, idealHeight: idealHeight)
        #else
        self
        #endif
    }

    /// Centers content at a readable width inside a wide container (library cards, search results).
    @ViewBuilder
    func macReadableWidth(_ maxWidth: CGFloat = 820) -> some View {
        #if targetEnvironment(macCatalyst)
        self.frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }
}
