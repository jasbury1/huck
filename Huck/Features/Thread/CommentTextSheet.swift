//
//  CommentTextSheet.swift
//  Huck
//
//  Created by James Asbury on 11/28/26.
//

import SwiftUI

/// A comment's text, set apart to be selected from.
///
/// Comments aren't selectable where they're listed: their rows swipe, and a
/// selection handle dragged sideways would be taken for a swipe. Selecting
/// part of one is asked for from its options instead, and done here, where
/// nothing else wants the drag — the convention in apps whose rows swipe.
/// Copying the whole comment needs none of this; see `CopyCommentTextButton`.
struct CommentText: Identifiable {
    let id = UUID()
    let author: String
    let text: String
}

/// Presents a comment's text to select from. `nil` outside a
/// `storyActionsEnabled()` subtree, where the menu row leaves itself out.
///
/// The sheet is owned by `commentTextSelectionEnabled()` rather than the
/// caller for the same reason as `AddToCollectionAction`: the caller is a
/// menu row, and a menu is gone by the time a sheet attached to it would
/// present.
struct SelectTextAction {
    let handler: (CommentText) -> Void
    func callAsFunction(_ comment: CommentText) { handler(comment) }
}

extension EnvironmentValues {
    @Entry var selectText: SelectTextAction?
}

/// The "Select Text" row in a comment's options.
struct SelectTextMenuButton: View {
    let author: String
    let text: String

    @Environment(\.selectText) private var selectText

    var body: some View {
        if let selectText {
            Button {
                selectText(CommentText(author: author, text: text))
            } label: {
                Label("Select Text", systemImage: "selection.pin.in.out")
            }
        }
    }
}

private struct CommentTextSelectionModifier: ViewModifier {
    @State private var shown: CommentText?

    func body(content: Content) -> some View {
        content
            .environment(\.selectText, SelectTextAction { shown = $0 })
            .sheet(item: $shown) { comment in
                CommentTextSheet(comment: comment)
            }
    }
}

extension View {
    /// Enables `@Environment(\.selectText)` for this view's subtree. Applied
    /// by `storyActionsEnabled()`.
    func commentTextSelectionEnabled() -> some View {
        modifier(CommentTextSelectionModifier())
    }
}

/// The comment in full, formatted as it is in the thread and selectable.
private struct CommentTextSheet: View {
    let comment: CommentText
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                FormattedTextView(text: comment.text)
                    .textSelection(.enabled)
                    // Links take the theme's link color: the accent, unless it
                    // wouldn't stand out from the text.
                    .themeLinkTint()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .themedScreenBackground()
            .navigationTitle(comment.author)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
