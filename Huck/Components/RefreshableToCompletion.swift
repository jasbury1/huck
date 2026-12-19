//
//  RefreshableToCompletion.swift
//  Huck
//
//  Created by James Asbury on 12/5/26.
//

import SwiftUI

extension View {
    /// `refreshable(action:)`, with the action run to completion whatever
    /// becomes of the task SwiftUI calls it on.
    ///
    /// SwiftUI cancels a refresh's task whenever the view that declares
    /// `refreshable` re-renders, as each render hands it a new action. A page
    /// re-renders during its own refresh for ordinary reasons: the indicator
    /// grows the top safe area as it appears, which a page laid out around its
    /// scroll geometry follows; and the refresh's own results land in the page
    /// one at a time. Both cancelled the profile's and the thread's refreshes,
    /// silently, since cancellation isn't a failure: the first before a single
    /// request went out, the second partway, leaving whatever hadn't arrived.
    ///
    /// Here the action runs in a task of its own, which the refresh awaits.
    /// The reload belongs to the data it updates rather than to one render of
    /// the page, so it finishes, and the indicator stays up until it has.
    func refreshableToCompletion(_ action: @escaping @MainActor () async -> Void) -> some View {
        refreshable {
            await Task { await action() }.value
        }
    }
}
