import AppIntents

/// "Add Paper from Link": opens PaperVoice on the Add from Link sheet with the link filled in.
/// Needs no App Group or extension, so it works with a free Apple ID. For the share sheet, build a
/// Shortcut with this action and turn on "Show in Share Sheet".
struct AddPaperFromLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Paper from Link"
    static let description = IntentDescription(
        "Opens PaperVoice and adds a paper from a web link, arXiv ID or DOI.",
        categoryName: "Library"
    )
    static let openAppWhenRun = true

    @Parameter(title: "Link", description: "A paper page, PDF link, arXiv ID or DOI.")
    var link: String

    @MainActor
    func perform() async throws -> some IntentResult {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { LinkImportService.shared.pendingLinkText = text }
        return .result()
    }
}

struct PaperVoiceShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddPaperFromLinkIntent(),
            phrases: ["Add a paper to \(.applicationName)", "Add paper from link in \(.applicationName)"],
            shortTitle: "Add Paper from Link",
            systemImageName: "link.badge.plus"
        )
    }
}
