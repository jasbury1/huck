//
//  OpenLinkIntent.swift
//  Huck
//
//  Created by James Asbury on 11/29/26.
//

import AppIntents

/// Opens a Hacker News link in Huck: a story, a comment in its thread, or a
/// profile. Available in Shortcuts, so a shortcut can open links shared from
/// Safari or anywhere else straight into the app.
struct OpenLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Hacker News Link"
    static let description = IntentDescription(
        "Opens a link to a Hacker News story, comment, or profile in Huck.",
        categoryName: "Reading"
    )

    /// The point of the intent is the page it opens, so the app comes forward
    /// before `perform()` runs.
    static var supportedModes: IntentModes { .foreground(.immediate) }
    /// The link is handed to the window's live navigation, which only the app
    /// itself holds.
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "Link", description: "A news.ycombinator.com link to a story, comment, or profile.")
    var link: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$link) in Huck")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard LinkRouter.shared.open(link) else {
            throw OpenLinkError.notHackerNews
        }
        return .result()
    }
}

/// Why a link couldn't be opened, as Shortcuts shows it.
enum OpenLinkError: Error, CustomLocalizedStringResourceConvertible {
    case notHackerNews

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notHackerNews:
            "Huck can open links to Hacker News stories, comments, and profiles. This link is to somewhere else."
        }
    }
}

/// Offers Open Hacker News Link in Shortcuts and Spotlight without anyone
/// having to build a shortcut first.
struct HuckShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenLinkIntent(),
            phrases: [
                "Open a Hacker News link in \(.applicationName)",
                "Open link in \(.applicationName)",
            ],
            shortTitle: "Open Link",
            systemImageName: "link"
        )
    }
}
