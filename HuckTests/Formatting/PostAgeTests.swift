//
//  PostAgeTests.swift
//  HuckTests
//

import Foundation
@testable import Huck
import Testing

struct PostAgeTests {
    /// A fixed calendar and moment, so the results don't depend on where or
    /// when the tests run.
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12))!
    }

    private func age(_ components: DateComponents) -> PostAge {
        let date = calendar.date(byAdding: components, to: now)!
        return PostAge.age(from: date, now: now, calendar: calendar)
    }

    @Test func countsEveryDayPastAMonth() {
        // A month and sixteen days back is 47 days — not the 16 left over
        // once the month is taken out.
        guard case let .days(days) = age(DateComponents(month: -1, day: -16)) else {
            Issue.record("Expected an age in days")
            return
        }
        #expect(days == 47)
    }

    @Test func switchesToMonthsAtTwoMonths() {
        guard case let .months(months) = age(DateComponents(month: -2, day: -16)) else {
            Issue.record("Expected an age in months")
            return
        }
        #expect(months == 2)
        // A day short of two calendar months is still counted in days.
        guard case .days = age(DateComponents(month: -2, day: 1)) else {
            Issue.record("Expected an age in days")
            return
        }
    }

    @Test func monthsUpToAYear() {
        guard case let .months(months) = age(DateComponents(month: -11, day: -20)) else {
            Issue.record("Expected an age in months")
            return
        }
        #expect(months == 11)
    }

    @Test func switchesToYearsAfterAYear() {
        guard case let .years(years) = age(DateComponents(year: -1, month: -3)) else {
            Issue.record("Expected an age in years")
            return
        }
        #expect(years == 1)
    }

    @Test func smallerUnitsUnderADay() {
        guard case let .hours(hours) = age(DateComponents(hour: -5)) else {
            Issue.record("Expected an age in hours")
            return
        }
        #expect(hours == 5)
        guard case let .minutes(minutes) = age(DateComponents(minute: -42)) else {
            Issue.record("Expected an age in minutes")
            return
        }
        #expect(minutes == 42)
    }

    @Test func aDateAheadOfTheClockReadsAsNow() {
        // A server timestamp a moment ahead of this device's clock.
        guard case .now = age(DateComponents(second: 30)) else {
            Issue.record("Expected now")
            return
        }
    }
}
