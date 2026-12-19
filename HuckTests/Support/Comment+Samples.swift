//
//  Comment+Samples.swift
//  HuckTests
//

import Foundation
@testable import Huck

/// Comments built the way a test reads, for exercising code that works on a
/// thread.
extension Comment {
    /// A comment as loaded from the server.
    static func loaded(
        id: Int,
        by author: String = "someone",
        level: Int = 0,
        at timestamp: Date = .now
    ) -> Comment {
        let item = FirebaseCommentData(
            id: id,
            type: "comment",
            by: author,
            kids: nil,
            parent: nil,
            text: "text",
            time: Int(timestamp.timeIntervalSince1970),
            deleted: nil,
            dead: nil
        )
        return Comment(firebase: item, nestingLevel: level)
    }
}
