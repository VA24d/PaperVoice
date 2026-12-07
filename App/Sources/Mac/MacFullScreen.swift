#if targetEnvironment(macCatalyst)
import Foundation
import UIKit

extension Notification.Name {
    /// Posted when system full screen is unavailable; the main window collapses its columns instead.
    static let macToggleFocusColumns = Notification.Name("PaperVoice.macToggleFocusColumns")
}

enum MacFullScreen {
    /// Toggles system full screen of the key window through the AppKit runtime (UIKit's responder chain does
    /// not reach NSWindow on Catalyst). Every step is optional-cast, so it cannot crash; if no key window is
    /// found, the main window collapses its columns instead.
    @MainActor
    static func toggle() {
        let toggle = NSSelectorFromString("toggleFullScreen:")
        if let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
           let app = appClass.value(forKey: "sharedApplication") as? NSObject,
           let window = app.value(forKey: "keyWindow") as? NSObject,
           window.responds(to: toggle) {
            _ = window.perform(toggle, with: nil)
            return
        }
        NotificationCenter.default.post(name: .macToggleFocusColumns, object: nil)
    }
}
#endif
