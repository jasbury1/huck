//
//  Theme.swift
//  Huck
//
//  Created by James Asbury on 12/4/26.
//

import SwiftUI

/// A look for the whole app: its light/dark scheme, its accent, and, for a
/// theme that paints its own, the colors of its surfaces.
///
/// Views don't read a theme's colors directly. They draw with the semantic
/// styles below — `.themeAccent`, `.themeBackground` and the rest — which
/// resolve against the theme in the environment, so a new theme needs no
/// changes outside its own definition (see `AppTheme`).
nonisolated struct Theme: Sendable {
    /// The scheme to force, or `nil` to follow the system's.
    var colorScheme: ColorScheme?
    /// Selection, links, and the app's other highlights.
    var accent: Color = .orange
    /// A switch that's on, if not the accent — for an accent a switch's white
    /// knob would vanish against.
    var switchTint: Color?
    /// Links in running text, if not the accent — for an accent the text
    /// around them shares, so they'd read as more of it.
    var linkTint: Color?
    /// The theme's own surface colors, or `nil` to keep the system's.
    var surfaces: Surfaces?

    /// The colors a theme paints behind content, by role. Each stands in for
    /// the system color of the same role.
    struct Surfaces: Sendable {
        /// Screens and plain lists — `systemBackground`.
        var background: Color
        /// Cards and fields set on the background — `secondarySystemBackground`.
        var secondaryBackground: Color
        /// Behind a grouped list's sections — `systemGroupedBackground`.
        var groupedBackground: Color
        /// A grouped list's rows — `secondarySystemGroupedBackground`.
        var groupedRowBackground: Color
    }

    /// The color this theme gives `role`.
    func color(for role: ThemeStyle.Role) -> Color {
        switch role {
        case .accent: accent
        case .switchAccent: switchTint ?? accent
        case .link: linkTint ?? accent
        case .background: background
        case .secondaryBackground: secondaryBackground
        case .groupedBackground: groupedBackground
        case .groupedRowBackground: groupedRowBackground
        }
    }

    var background: Color {
        surfaces?.background ?? Color(.systemBackground)
    }

    var secondaryBackground: Color {
        surfaces?.secondaryBackground ?? Color(.secondarySystemBackground)
    }

    var groupedBackground: Color {
        surfaces?.groupedBackground ?? Color(.systemGroupedBackground)
    }

    var groupedRowBackground: Color {
        surfaces?.groupedRowBackground ?? Color(.secondarySystemGroupedBackground)
    }
}

nonisolated extension EnvironmentValues {
    /// The theme chosen in Settings, set at the app's root. The system theme
    /// until then.
    @Entry var theme = Theme(colorScheme: nil)
}

// MARK: - Semantic styles

/// One of the theme's colors, resolved against the theme in the environment
/// wherever it's drawn — so views can use it like any built-in style without
/// reading the theme themselves.
nonisolated struct ThemeStyle: ShapeStyle {
    /// What a color is for, each theme deciding its own.
    enum Role: Sendable {
        case accent
        case switchAccent
        case link
        case background
        case secondaryBackground
        case groupedBackground
        case groupedRowBackground
    }

    let role: Role

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.theme.color(for: role)
    }
}

extension ShapeStyle where Self == ThemeStyle {
    /// The theme's accent: selection, links, toggles.
    static var themeAccent: ThemeStyle { ThemeStyle(role: .accent) }
    static var themeBackground: ThemeStyle { ThemeStyle(role: .background) }
    static var themeSecondaryBackground: ThemeStyle { ThemeStyle(role: .secondaryBackground) }
    static var themeGroupedBackground: ThemeStyle { ThemeStyle(role: .groupedBackground) }
    static var themeGroupedRowBackground: ThemeStyle { ThemeStyle(role: .groupedRowBackground) }
}

// MARK: - Screens

extension View {
    /// Tints the view with the theme's accent: links, toggles, buttons.
    /// (`.themeTint()` can't be written, as `tint` takes an optional
    /// style and the member can't be inferred through it.)
    func themeTint() -> some View {
        tint(ThemeStyle(role: .accent))
    }

    /// Tints the links in the text inside with the theme's link color.
    func themeLinkTint() -> some View {
        tint(ThemeStyle(role: .link))
    }

    /// Paints a scrolling screen — a `List`, `Form`, or `ScrollView` — with the
    /// theme's background in place of the system's: `grouped` for an
    /// inset-grouped list or form, plain otherwise. Under a system theme it
    /// draws exactly what the system would.
    func themedScreenBackground(grouped: Bool = false) -> some View {
        scrollContentBackground(.hidden)
            .background {
                Rectangle()
                    .fill(grouped ? .themeGroupedBackground : .themeBackground)
                    .ignoresSafeArea()
            }
    }

    /// Draws the toggles inside as switches in the theme's switch color.
    func themedSwitches() -> some View {
        toggleStyle(ThemedSwitchToggleStyle())
    }

    /// Gives a list's rows the theme's colors: a grouped list's the row color,
    /// a plain list's none of their own, so the screen's background shows
    /// through — a plain row is otherwise opaque even with the list's own
    /// background hidden. Apply it to the rows, or to a `Group` or `Section`
    /// around them.
    func themedRowBackground(grouped: Bool = true) -> some View {
        listRowBackground(
            Rectangle().fill(grouped ? AnyShapeStyle(.themeGroupedRowBackground) : AnyShapeStyle(.clear))
        )
    }
}

/// A standard switch, on in the theme's switch color rather than the tint
/// around it. See `View.themedSwitches()`.
private struct ThemedSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .tint(ThemeStyle(role: .switchAccent))
    }
}
