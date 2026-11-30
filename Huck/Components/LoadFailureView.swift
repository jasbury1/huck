//
//  LoadFailureView.swift
//  Huck
//
//  Created by James Asbury on 11/29/26.
//

import SwiftUI

/// What a page shows when it has nothing to show because loading failed: what
/// couldn't load, why, and a way to try again.
///
/// One of the app's three ways of reporting a failure — see "Errors" in
/// `Networking/README.md`. Used where the failure leaves the page empty; a page
/// with content already on screen keeps it, and reports the failure more
/// quietly (`LoadMoreFailureView`, `StatusBanner`).
struct LoadFailureView: View {
    /// What couldn't load, as a title: "Couldn't Load Stories".
    let title: LocalizedStringKey
    let error: any Error
    let retry: () async -> Void

    @State private var isRetrying = false

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: error.systemImage)
        } description: {
            Text(error.readerMessage)
        } actions: {
            RetryButton(isRetrying: $isRetrying, retry: retry)
                .buttonStyle(.bordered)
        }
    }
}

/// The foot of a list whose next page failed to load: why, and a way to try
/// again. The pages above it stay where they are.
struct LoadMoreFailureView: View {
    let error: any Error
    let retry: () async -> Void

    @State private var isRetrying = false

    var body: some View {
        VStack(spacing: 10) {
            Text(error.readerMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            RetryButton(isRetrying: $isRetrying, retry: retry)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding()
        .frame(maxWidth: .infinity)
    }
}

/// "Try Again", swapping to a spinner while the retry runs so it can't be sent
/// twice.
private struct RetryButton: View {
    @Binding var isRetrying: Bool
    let retry: () async -> Void

    var body: some View {
        Button {
            Task {
                isRetrying = true
                await retry()
                isRetrying = false
            }
        } label: {
            // The title stays in the layout under the spinner, so the button
            // doesn't change size.
            Text("Try Again")
                .opacity(isRetrying ? 0 : 1)
                .overlay {
                    if isRetrying { ProgressView() }
                }
        }
        .disabled(isRetrying)
        // Content, so it takes the app's orange rather than the chrome's
        // primary.
        .tint(.orange)
        .accessibilityLabel(isRetrying ? Text("Trying Again") : Text("Try Again"))
    }
}

/// The foot of a paged list: a spinner that loads the next page as it scrolls
/// into view, or, if that load failed, the failure and a way to retry. Shared
/// by every paged list, so they all page and fail the same way.
struct PagingFooter: View {
    let hasMore: Bool
    let error: (any Error)?
    let loadMore: () async -> Void

    var body: some View {
        if let error {
            LoadMoreFailureView(error: error, retry: loadMore)
        } else if hasMore {
            ProgressView()
                .padding()
                .frame(maxWidth: .infinity)
                // Only realised once the list has scrolled to the end, so this
                // is what pages in the rest.
                .onAppear {
                    Task { await loadMore() }
                }
        }
    }
}

#Preview("Page") {
    LoadFailureView(title: "Couldn't Load Stories", error: APIError.offline) {
        try? await Task.sleep(for: .seconds(1))
    }
}

#Preview("Footer") {
    LoadMoreFailureView(error: APIError.serviceUnavailable) {
        try? await Task.sleep(for: .seconds(1))
    }
}
