//
//  StoryByline.swift
//  Huck
//
//  Created by James Asbury on 12/4/26.
//

import SwiftUI

/// A story's byline, "By author · 10h", shared by the story row and the
/// thread's header. The author opens their profile; the age after it is set
/// lighter, as it isn't tappable. The caller sets the font.
struct StoryByline: View {
    let author: String
    let timestamp: Date
    let showAuthor: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: showAuthor) {
                Text("By \(author)")
                    .foregroundStyle(.gray)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Posted by \(author)"))
            .accessibilityHint(Text("Shows their profile"))

            // Not interactive, so in a story row a tap on it is left to the
            // row behind, which opens the comments.
            Group {
                Text(verbatim: "·")
                    .accessibilityHidden(true)
                Text(timestamp.ageString())
                    .fixedSize()
                    .accessibilityLabel(Text("Posted \(timestamp, format: .relative(presentation: .named))"))
            }
            // A shade lighter than the author's gray, but still easy to read.
            .foregroundStyle(.gray.opacity(0.75))
            .allowsHitTesting(false)
        }
    }
}
