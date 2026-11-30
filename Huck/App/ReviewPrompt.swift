//
//  ReviewPrompt.swift
//  Huck
//
//  Created by James Asbury on 11/29/26.
//

import Foundation
import StoreKit
import SwiftUI

/// When to ask for an App Store rating: once someone has clearly settled in,
/// at most once per version, and never in the middle of something.
///
/// The system shows the prompt at most three times a year whatever we ask,
/// so this only decides when asking would be welcome — after enough threads
/// read, over enough days, that the reader knows what they think of the app.
/// Asked for from a feed coming back into view, the pause between one thread
/// and the next.
enum ReviewPrompt {
    /// Threads read before asking.
    private static let threadsBeforeAsking = 15
    /// Days since the first thread was read before asking.
    private static let daysBeforeAsking = 4

    private static let threadsReadKey = "review.threadsRead"
    private static let firstReadKey = "review.firstRead"
    private static let lastAskedVersionKey = "review.lastAskedVersion"

    private static var defaults: UserDefaults { .standard }

    /// Notes a thread read. Called as each thread opens.
    static func recordThreadRead() {
        if defaults.object(forKey: firstReadKey) == nil {
            defaults.set(Date.now, forKey: firstReadKey)
        }
        defaults.set(defaults.integer(forKey: threadsReadKey) + 1, forKey: threadsReadKey)
    }

    /// Whether to ask now. Asking again in the same version never helps, and
    /// a debug build is never asked.
    static var isDue: Bool {
        guard !BuildConfiguration.isDebugBuild,
              defaults.string(forKey: lastAskedVersionKey) != currentVersion,
              defaults.integer(forKey: threadsReadKey) >= threadsBeforeAsking,
              let firstRead = defaults.object(forKey: firstReadKey) as? Date,
              let days = Calendar.current.dateComponents([.day], from: firstRead, to: .now).day,
              days >= daysBeforeAsking else {
            return false
        }
        return true
    }

    /// Records that the reader was asked, so this version won't ask again.
    static func recordAsked() {
        defaults.set(currentVersion, forKey: lastAskedVersionKey)
    }

    private static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }
}

private struct ReviewPromptModifier: ViewModifier {
    @Environment(\.requestReview) private var requestReview

    func body(content: Content) -> some View {
        content
            .task {
                guard ReviewPrompt.isDue else { return }
                // Let the screen settle first, so the prompt doesn't land on
                // a reader mid-tap.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                ReviewPrompt.recordAsked()
                requestReview()
            }
    }
}

extension View {
    /// Asks for a rating as this view appears, if `ReviewPrompt` says it's
    /// time. For a screen readers come back to between reading.
    func requestsReviewWhenDue() -> some View {
        modifier(ReviewPromptModifier())
    }
}
