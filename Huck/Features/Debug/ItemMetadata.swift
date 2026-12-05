//
//  ItemMetadata.swift
//  Huck
//
//  Created by James Asbury on 11/28/26.
//

import SwiftUI
import UIKit

/// A story's or comment's fields exactly as the app holds them — ids, raw
/// timestamps, the unrendered text — for inspecting from its options menu.
/// Debug builds only; see `metadataInspectionEnabled()`.
struct ItemMetadata: Identifiable {
    struct Field: Identifiable {
        let name: String
        let value: String
        var id: String { name }
    }

    let id = UUID()
    let title: String
    let fields: [Field]

    /// Every field as `name: value` lines, for pasting into a bug report.
    var plainText: String {
        fields.map { "\($0.name): \($0.value)" }.joined(separator: "\n")
    }

    /// A missing value, shown as such rather than as an empty row.
    private static let none = "nil"

    private static func timestamp(_ date: Date) -> String {
        "\(Int(date.timeIntervalSince1970)) (\(date.formatted(.iso8601)))"
    }
}

extension ItemMetadata {
    init(story: StoryModel) {
        title = "Story \(story.id)"
        fields = [
            Field(name: "id", value: String(story.id)),
            Field(name: "type", value: String(describing: story.storyType)),
            Field(name: "title", value: story.title),
            Field(name: "by", value: story.by),
            Field(name: "time", value: Self.timestamp(story.timestamp)),
            Field(name: "score", value: String(story.score)),
            Field(name: "descendants", value: String(story.commentCount)),
            Field(name: "url", value: story.url?.absoluteString ?? Self.none),
            Field(
                name: "pollOptionIDs",
                value: story.isPoll
                    ? story.pollOptionIDs.map(String.init).joined(separator: ", ")
                    : Self.none
            ),
            Field(name: "text", value: story.text ?? Self.none),
        ]
    }

    init(comment: Comment) {
        title = "Comment \(comment.itemID.map(String.init) ?? "(pending)")"
        fields = [
            Field(name: "id", value: String(comment.id)),
            Field(name: "itemID", value: comment.itemID.map(String.init) ?? Self.none),
            Field(name: "by", value: comment.author),
            Field(name: "time", value: Self.timestamp(comment.timestamp)),
            Field(name: "points", value: String(comment.points)),
            Field(name: "nestingLevel", value: String(comment.nestingLevel)),
            Field(name: "text", value: comment.text),
        ]
    }

    init(comment: UserComment) {
        title = "Comment \(comment.id)"
        fields = [
            Field(name: "id", value: String(comment.id)),
            Field(name: "by", value: comment.author),
            Field(name: "time", value: Self.timestamp(comment.timestamp)),
            Field(name: "storyId", value: comment.storyId.map(String.init) ?? Self.none),
            Field(name: "storyTitle", value: comment.storyTitle ?? Self.none),
            Field(name: "text", value: comment.text),
        ]
    }
}

// MARK: - Action

/// Presents an item's metadata. `nil` in the environment wherever it isn't
/// offered — any release build — so menu rows can leave themselves out.
///
/// The sheet is owned by `metadataInspectionEnabled()` rather than the caller
/// for the same reason as `AddToCollectionAction`: the caller is a menu row,
/// and a menu is gone by the time a sheet attached to it would present.
struct ShowMetadataAction {
    let handler: (ItemMetadata) -> Void
    func callAsFunction(_ metadata: ItemMetadata) { handler(metadata) }
}

extension EnvironmentValues {
    @Entry var showMetadata: ShowMetadataAction?
}

/// The "Show Metadata" row in a story's or comment's options. Shows nothing
/// outside debug builds.
struct ShowMetadataMenuButton: View {
    let metadata: ItemMetadata

    @Environment(\.showMetadata) private var showMetadata

    var body: some View {
        if let showMetadata {
            Button {
                showMetadata(metadata)
            } label: {
                Label("Show Metadata", systemImage: "info.circle")
            }
        }
    }
}

private struct MetadataInspectionModifier: ViewModifier {
    @State private var shown: ItemMetadata?

    func body(content: Content) -> some View {
        content
            .environment(
                \.showMetadata,
                DebugMode.isAvailable
                    ? ShowMetadataAction { shown = $0 }
                    : nil
            )
            .sheet(item: $shown) { metadata in
                MetadataSheet(metadata: metadata)
            }
    }
}

extension View {
    /// Enables `@Environment(\.showMetadata)` for this view's subtree, in
    /// debug builds. Applied by `storyActionsEnabled()`.
    func metadataInspectionEnabled() -> some View {
        modifier(MetadataInspectionModifier())
    }
}

// MARK: - Sheet

/// One row per field, its value monospaced and selectable, with the whole set
/// copyable at once.
private struct MetadataSheet: View {
    let metadata: ItemMetadata
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(metadata.fields) { field in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: field.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: field.value)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
                .themedRowBackground()
            }
            .themedScreenBackground(grouped: true)
            .navigationTitle(metadata.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        UIPasteboard.general.string = metadata.plainText
                    } label: {
                        Label("Copy All", systemImage: "doc.on.doc")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
