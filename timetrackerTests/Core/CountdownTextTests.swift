import Foundation
import Testing
@testable import timetracker

@MainActor
struct CountdownTextTests {
    @Test
    func countsWholeCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 23, minute: 50)))
        func text(_ year: Int, _ month: Int, _ day: Int) throws -> String {
            let date = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day)))
            return TimeDisplayFormatter.countdown(to: date, now: now, calendar: calendar)
        }

        #expect(try text(2026, 1, 11) == "1 day")
        #expect(try text(2026, 3, 13) == "2 months, 3 days")
        #expect(try text(2026, 1, 10) == "today")
        #expect(try text(2026, 1, 9) == "yesterday")
    }
}
