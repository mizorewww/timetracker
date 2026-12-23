import Foundation

nonisolated extension AnalyticsStore {
    func rhythm(
        items: [AnalyticsBoundedSegment],
        calendar: Calendar
    ) -> AnalyticsRhythm {
        let durations = items.map(\.durationSeconds).filter { $0 > 0 }
        let gross = durations.reduce(0, +)
        let dailyTotals = TimeAggregationService.secondsByDay(
            intervals: items.map(\.interval),
            calendar: calendar
        )
        let hourly = hourlySeconds(items: items, calendar: calendar)
        let peak = AnalyticsSelectionPolicy.peakHour(in: hourly)
        let longestContinuous = longestMergedDuration(items: items)

        return AnalyticsRhythm(
            activeDayCount: dailyTotals.count,
            dailyAverageGrossSeconds: dailyTotals.isEmpty ? 0 : gross / dailyTotals.count,
            peakHour: peak?.hour,
            peakHourSeconds: peak?.seconds ?? 0,
            longestContinuousSeconds: longestContinuous,
            averageSegmentSeconds: durations.isEmpty ? 0 : gross / durations.count,
            segmentCount: durations.count
        )
    }

    func quality(items: [AnalyticsBoundedSegment]) -> AnalyticsQuality {
        let overview = overview(items: items)
        let durations = items.map(\.durationSeconds).filter { $0 > 0 }
        let shortCount = durations.filter { $0 < 5 * 60 }.count
        let sorted = items.sorted {
            if $0.interval.start == $1.interval.start {
                return $0.segment.id < $1.segment.id
            }
            return $0.interval.start < $1.interval.start
        }
        let switchCount = zip(sorted, sorted.dropFirst()).reduce(0) { result, pair in
            result + (pair.0.segment.dailyTaskID == pair.1.segment.dailyTaskID ? 0 : 1)
        }

        return AnalyticsQuality(
            overlapRatio: overview.grossSeconds > 0
                ? Double(overview.overlapSeconds) / Double(overview.grossSeconds)
                : 0,
            switchCount: switchCount,
            shortSegmentCount: shortCount,
            shortSegmentRatio: durations.isEmpty ? 0 : Double(shortCount) / Double(durations.count)
        )
    }

    func seconds(
        in interval: DateInterval,
        segments: [AnalyticsSegmentRecord],
        mode: AggregationMode,
        now: Date
    ) -> Int {
        let items = boundedSegments(segments, in: interval, now: now)
        switch mode {
        case .gross:
            return items.reduce(0) { $0 + $1.durationSeconds }
        case .wallClock:
            return TimeAggregationService.mergeOverlappingIntervals(items.map(\.interval)).reduce(0) {
                $0 + Int($1.end.timeIntervalSince($1.start))
            }
        }
    }

    func hourlySeconds(items: [AnalyticsBoundedSegment], calendar: Calendar) -> [Int: Int] {
        items.reduce(into: [Int: Int]()) { result, item in
            var cursor = item.interval.start
            while cursor < item.interval.end {
                let hour = calendar.component(.hour, from: cursor)
                let nextHour = calendar.dateInterval(of: .hour, for: cursor)?.end ?? item.interval.end
                let end = min(nextHour, item.interval.end)
                result[hour, default: 0] += max(0, Int(end.timeIntervalSince(cursor)))
                cursor = end
            }
        }
    }

    func longestMergedDuration(items: [AnalyticsBoundedSegment]) -> Int {
        TimeAggregationService.mergeOverlappingIntervals(items.map(\.interval)).map {
            Int($0.end.timeIntervalSince($0.start))
        }.max() ?? 0
    }
}
