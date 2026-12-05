//
//  LinkRouter.swift
//  Huck
//
//  Created by James Asbury on 11/29/26.
//

import Foundation

/// Hands links opened from outside the app — a `huck://` URL, or the Open in
/// Huck shortcut — to the window that shows them.
///
/// Both arrive outside any view: a URL at the scene, a shortcut in its intent's
/// `perform()`. So they're left here, and `ContentView` takes them up: it
/// switches to the Feed tab, which opens the page.
@MainActor
@Observable
final class LinkRouter {
    /// The one router, shared by the scene and the app's intents.
    static let shared = LinkRouter()

    /// The page waiting to be opened, cleared once it has been.
    var pending: ItemNavigation?

    private init() {}

    /// Opens a link to a Hacker News story, comment, or profile — on the site
    /// itself, or under the `huck://` scheme. Returns `false`, opening nothing,
    /// for any other link.
    @discardableResult
    func open(_ url: URL) -> Bool {
        guard let navigation = ItemNavigation(hackerNewsURL: url) else { return false }
        pending = navigation
        return true
    }
}
