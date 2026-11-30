//
//  StatusBanner.swift
//  Huck
//
//  Created by James Asbury on 11/29/26.
//

import SwiftUI

/// A small glass capsule floating over the bottom of a screen, reporting
/// something that just happened — a story hidden, a refresh that didn't go
/// through — with an optional action, as Mail and Photos confirm a removal.
///
/// It says its piece and leaves on its own; see `statusBanner(_:)`.
struct StatusBanner: View {
    /// Already localized, so it's shown as is.
    let title: String
    let systemImage: String
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: 16) {
            Label { Text(title) } icon: { Image(systemName: systemImage) }
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.subheadline.weight(.semibold))
                    .tint(.orange)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal)
        // Announced, since it appears away from where VoiceOver is.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

/// A banner for `statusBanner(_:)`: what to show, keyed so a repeat of the same
/// message restarts its timer.
struct StatusBannerItem: Identifiable {
    let id = UUID()
    /// Already localized, so it's shown as is.
    let title: String
    let systemImage: String
    var actionTitle: LocalizedStringKey?
    var action: (() -> Void)?

    /// A refresh that failed while content stayed on screen.
    static func refreshFailed(_ error: any Error) -> StatusBannerItem {
        StatusBannerItem(
            title: String(localized: "Couldn't refresh. \(error.readerMessage)", comment: "Banner after pull-to-refresh fails; the argument is the reason."),
            systemImage: error.systemImage
        )
    }
}

private struct StatusBannerModifier: ViewModifier {
    @Binding var item: StatusBannerItem?

    /// How long a banner stays up.
    private static let duration = Duration.seconds(4)

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let item {
                    StatusBanner(
                        title: item.title,
                        systemImage: item.systemImage,
                        actionTitle: item.actionTitle,
                        action: item.action.map { action in
                            {
                                action()
                                withAnimation { self.item = nil }
                            }
                        }
                    )
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    // Restarted by each new banner, so the latest one gets its
                    // full time.
                    .task(id: item.id) {
                        AccessibilityNotification.Announcement(item.title).post()
                        try? await Task.sleep(for: Self.duration)
                        guard !Task.isCancelled else { return }
                        withAnimation { self.item = nil }
                    }
                }
            }
            .animation(.default, value: item?.id)
    }
}

extension View {
    /// Floats `item` over the bottom of this view for a few seconds, then
    /// clears it.
    func statusBanner(_ item: Binding<StatusBannerItem?>) -> some View {
        modifier(StatusBannerModifier(item: item))
    }
}

#Preview {
    Color.clear
        .statusBanner(.constant(.refreshFailed(APIError.offline)))
}
