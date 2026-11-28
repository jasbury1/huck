//
//  PostAge.swift
//  Huck
//
//  Created by James Asbury on 12/27/25.
//

import Foundation

enum PostAge {
    case now
    case minutes(Int)
    case hours(Int)
    case days(Int)
    case months(Int)
    case years(Int)
    case unknown

    /// How long ago `date` was, in the largest unit that fits. Days and years
    /// are counted on the calendar, so they follow the reader's days — a
    /// change of clocks included.
    static func age(from date: Date, now: Date = .now, calendar: Calendar = .current) -> PostAge {
        // Not a `DateInterval`, which traps if `date` is later than `now` —
        // as it can be by a moment when this device's clock trails the
        // server's. Such a date reads as "now".
        let timeInterval = now.timeIntervalSince(date)
        if timeInterval < 60 {
            return .now
        }
        if timeInterval < 60 * 60 {
            let minutes = Int(timeInterval / 60)
            return .minutes(minutes)
        }
        if timeInterval < 60 * 60 * 24 {
            let hours = Int(timeInterval / (60 * 60))
            return .hours(hours)
        }
        // Components are a breakdown, not alternatives: two months and sixteen
        // days comes back as `month: 2, day: 16`. So the months come from one
        // breakdown, and the days from another that has no months to give
        // them to.
        let span = calendar.dateComponents([.year, .month], from: date, to: now)
        if let years = span.year, years > 0 {
            return .years(years)
        }
        // Months only from two whole calendar months on — around 59 to 62
        // days, as months run — so "1mo" never stands for anything from 30
        // to 59 days. Counted on the calendar rather than from a number of
        // days, which would sometimes turn "59d" into "1mo".
        if let months = span.month, months >= 2 {
            return .months(months)
        }
        if let days = calendar.dateComponents([.day], from: date, to: now).day {
            return .days(days)
        }
        return .unknown
    }
}

extension Date {
    func ageString() -> String {
        let age = PostAge.age(from: self)
        return switch age {
        case .now:
            "now"
        case let .minutes(m):
            "\(m)m"
        case let .hours(h):
            "\(h)h"
        case let .days(d):
            "\(d)d"
        case let .months(mo):
            "\(mo)mo"
        case let .years(y):
            "\(y)y"
        case .unknown:
            "unknown"
        }
    }
}
