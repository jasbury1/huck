//
//  ThumbnailSize.swift
//  Huck
//
//  Created by James Asbury on 12/4/26.
//

import SwiftUI

/// How large story rows draw their thumbnails, or whether they draw them at
/// all, chosen in Settings.
///
/// Raw values are spelled out rather than left implicit because they're what
/// gets written to `UserDefaults`, as with `AppAppearance`.
enum ThumbnailSize: String, CaseIterable, Identifiable {
    case small
    case medium
    /// The default: about the height of a one-line story row, so the image
    /// fills it.
    case large
    /// No thumbnails, and none fetched for the feeds either.
    case hidden

    /// The `@AppStorage` key, shared by the Settings picker and the root that
    /// applies the choice.
    nonisolated static let storageKey = "feed.thumbnailSize"

    /// The largest side any choice gives, in points, which the thumbnail
    /// cache downsamples to.
    nonisolated static let largestSide: CGFloat = 84

    /// The stored choice, for code outside a view — the feeds deciding whether
    /// to prefetch thumbnails.
    nonisolated static var stored: ThumbnailSize {
        UserDefaults.standard.string(forKey: storageKey).flatMap(ThumbnailSize.init(rawValue:)) ?? .large
    }

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .hidden: "Hidden"
        }
    }

    var systemImage: String {
        switch self {
        case .small: "s.square"
        case .medium: "m.square"
        case .large: "l.square"
        case .hidden: "eye.slash"
        }
    }

    /// The side of the square thumbnail, in points, or `nil` when hidden.
    var side: CGFloat? {
        switch self {
        case .small: 56
        case .medium: 70
        case .large: Self.largestSide
        case .hidden: nil
        }
    }
}

extension EnvironmentValues {
    @Entry var thumbnailSize = ThumbnailSize.large
}
