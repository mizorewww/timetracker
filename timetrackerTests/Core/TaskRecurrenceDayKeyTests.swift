import Foundation
import Testing
@testable import timetracker

struct TaskRecurrenceDayKeyTests {
    @Test(arguments: [
        // One instant is a different day in each rule's fixed time zone.
        ("2026-07-20T16:30:00Z", "Asia/Singapore", "2026-07-21"),
        ("2026-07-20T16:30:00Z", "America/Los_Angeles", "2026-07-20"),
        // Midnight right after the clocks move forward, then back.
        ("2026-03-09T06:59:59Z", "America/Los_Angeles", "2026-03-08"),
        ("2026-03-09T07:00:00Z", "America/Los_Angeles", "2026-03-09"),
        ("2026-11-02T07:59:59Z", "America/Los_Angeles", "2026-11-01"),
        ("2026-11-02T08:00:00Z", "America/Los_Angeles", "2026-11-02"),
    ])
    func dayKeyFollowsTheRulesTimeZone(instant: String, zone: String, dayKey: String) throws {
        let date = try Date(instant, strategy: .iso8601)
        let timeZone = try #require(TimeZone(identifier: zone))

        #expect(TaskRecurrenceDayKey.value(for: date, timeZone: timeZone) == dayKey)
    }

    @Test(arguments: [
        ("Pacific/Kiritimati", "2026-07-20T10:00:00Z"),
        ("America/Adak", "2026-07-21T09:00:00Z"),
    ])
    func dayKeyParsesAtMidnightInItsTimeZone(zone: String, midnight: String) throws {
        let timeZone = try #require(TimeZone(identifier: zone))
        let expected = try Date(midnight, strategy: .iso8601)

        #expect(TaskRecurrenceDayKey.date(from: "2026-07-21", timeZone: timeZone) == expected)
    }

    @Test(arguments: [
        ("2026-02-30", "Pacific/Kiritimati"),
        ("2026-7-21", "America/Adak"),
    ])
    func invalidDayKeysAreRejected(dayKey: String, zone: String) throws {
        let timeZone = try #require(TimeZone(identifier: zone))

        #expect(TaskRecurrenceDayKey.date(from: dayKey, timeZone: timeZone) == nil)
    }
}
