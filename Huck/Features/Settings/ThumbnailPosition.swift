//
//  ThumbnailPosition.swift
//  Huck
//
//  Created by James Asbury on 10/11/26.
//

import SwiftUI

/// Which side of a story row its thumbnail sits on, chosen in Settings.
///
/// Raw values are spelled out rather than left implicit because they're what
/// gets written to `UserDefaults`, as with `AppAppearance`. A value no longer
/// offered (the retired "auto") falls back to the default.
enum ThumbnailPosition: String, CaseIterable, Identifiable {
    /// The default.
    case left
    case right

    /// The `@AppStorage` key, shared by the Settings picker and the root that
    /// applies the choice.
    static let storageKey = "feed.thumbnailPosition"

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .left: "Left"
        case .right: "Right"
        }
    }

    var systemImage: String {
        switch self {
        case .left: "rectangle.lefthalf.filled"
        case .right: "rectangle.righthalf.filled"
        }
    }
}

extension EnvironmentValues {
    @Entry var thumbnailPosition = ThumbnailPosition.left
}
