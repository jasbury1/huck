//
//  AppTheme.swift
//  Huck
//
//  Created by James Asbury on 9/23/26.
//

import SwiftUI

/// The themes offered in Settings. To add one, add a case here with its title,
/// icon, and `Theme`; nothing else in the app needs to change.
///
/// Raw values are spelled out rather than left implicit because they're what
/// gets written to `UserDefaults`: renaming a case would silently strand a
/// choice someone had already made.
enum AppTheme: String, CaseIterable, Identifiable {
    /// Follow the system's light/dark setting.
    case system
    case light
    case dark
    /// Dark, on a cool blue-grey rather than black, with a white accent. The
    /// default.
    case coolGrey

    /// The theme until one is chosen in Settings.
    static let `default` = AppTheme.coolGrey

    /// The `@AppStorage` key, shared by the Settings picker and the root that
    /// applies the choice so the two can't drift onto different identifiers.
    /// Named for the light/dark choice this setting began as, and kept so that
    /// choice carries over.
    static let storageKey = "appearance.colorScheme"

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        case .coolGrey: "Cool Grey"
        }
    }

    var systemImage: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        case .coolGrey: "moon.stars"
        }
    }

    var theme: Theme {
        switch self {
        case .system: Theme(colorScheme: nil)
        case .light: Theme(colorScheme: .light)
        case .dark: Theme(colorScheme: .dark)
        // Orange switches, as a white one's knob is lost on its track, and
        // orange links, as white ones are lost in the white text around them.
        case .coolGrey:
            Theme(colorScheme: .dark, accent: .white, switchTint: .orange, linkTint: .orange, surfaces: .coolGrey)
        }
    }
}

private extension Theme.Surfaces {
    /// A slate grey with a little blue in it, each surface a step lighter than
    /// the one it sits on.
    static let coolGrey = Theme.Surfaces(
        background: Color(red: 0.133, green: 0.145, blue: 0.180),
        secondaryBackground: Color(red: 0.173, green: 0.184, blue: 0.227),
        groupedBackground: Color(red: 0.133, green: 0.145, blue: 0.180),
        groupedRowBackground: Color(red: 0.173, green: 0.184, blue: 0.227)
    )
}
