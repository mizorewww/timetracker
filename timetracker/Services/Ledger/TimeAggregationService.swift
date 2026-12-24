import Foundation

nonisolated extension DateInterval {
    /// The seconds the clock moves on. Unlike cut lengths, those of parts that
    /// touch add up to that of the whole.
    var wholeSeconds: Int {
        Int(end.timeIntervalSinceReferenceDate.rounded(.down)) - Int(start.timeIntervalSinceReferenceDate.rounded(.down))
    }
}

nonisolated enum TimeAggregationService {
    static func mergeOverlappingIntervals(_ intervals: [DateInterval]) -> [DateInterval] {
        let sorted = intervals.sorted { $0.start < $1.start }
        var merged: [DateInterval] = []

        for interval in sorted {
            guard let last = merged.last else {
                merged.append(interval)
                continue
            }

            if interval.start <= last.end {
                let end = max(last.end, interval.end)
                merged[merged.count - 1] = DateInterval(start: last.start, end: end)
            } else {
                merged.append(interval)
            }
        }

        return merged
    }

    /// Splits elapsed seconds at calendar-day boundaries. Calendar arithmetic is
    /// used instead of fixed 24-hour steps so DST transitions remain correct.
    static func secondsByDay(
        intervals: [DateInterval],
        calendar: Calendar = .current
    ) -> [Date: Int] {
        var totals: [Date: Int] = [:]
        for interval in intervals where interval.duration > 0 {
            var cursor = calendar.startOfDay(for: interval.start)
            while cursor < interval.end {
                guard let nextDay = calendar.dateInterval(of: .day, for: cursor)?.end else { break }
                let sliceStart = max(interval.start, cursor)
                let sliceEnd = min(interval.end, nextDay)
                if sliceEnd > sliceStart {
                    totals[cursor, default: 0] += DateInterval(start: sliceStart, end: sliceEnd).wholeSeconds
                }
                cursor = nextDay
            }
        }
        return totals
    }
}
