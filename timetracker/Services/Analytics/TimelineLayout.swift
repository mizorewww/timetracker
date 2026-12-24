import CoreGraphics
import Foundation

/// A day's records on a strip of time that runs from top to bottom.
///
/// Time passes evenly except in two places: a long break shrinks to
/// `breakExtent`, and time stretches where a record would be shorter than
/// `minimumBar`. A bar is therefore always where its record is, and only
/// records of the same time stand side by side.
nonisolated struct TimelineLayout {
    struct Bar {
        let entry: AnalyticsTimelineEntry
        let span: ClosedRange<CGFloat>
        let lane: Int
        /// How many lanes the records around this time need.
        let laneCount: Int
    }

    struct Break {
        let interval: DateInterval
        let span: ClosedRange<CGFloat>
    }

    private static let pointsPerSecond: CGFloat = 40 / 3600
    private static let longestEvenBreak: TimeInterval = 3600

    let bars: [Bar]
    let breaks: [Break]
    /// Every start and end, and where it is on the strip.
    private let dates: [Date]
    private let offsets: [CGFloat]

    var length: CGFloat {
        offsets.last ?? 0
    }

    /// `entries` are in the order of their starts.
    init(entries: [AnalyticsTimelineEntry], minimumBar: CGFloat, breakExtent: CGFloat) {
        var lanes: [(lane: Int, group: Int)] = []
        var laneCounts: [Int] = []
        var breaks: [DateInterval] = []
        var laneEnds: [Date] = []
        for entry in entries {
            if laneEnds.allSatisfy({ $0 <= entry.startedAt }) {
                if let end = laneEnds.max(), entry.startedAt.timeIntervalSince(end) > Self.longestEvenBreak {
                    breaks.append(DateInterval(start: end, end: entry.startedAt))
                }
                laneEnds = []
                laneCounts.append(0)
            }
            let lane = laneEnds.firstIndex { $0 <= entry.startedAt } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(entry.endedAt) } else { laneEnds[lane] = entry.endedAt }
            laneCounts[laneCounts.count - 1] = laneEnds.count
            lanes.append((lane, laneCounts.count - 1))
        }

        let dates = Set(entries.flatMap { [$0.startedAt, $0.endedAt] }).sorted()
        let index = Dictionary(uniqueKeysWithValues: zip(dates, dates.indices))
        var extents = zip(dates, dates.dropFirst()).map { CGFloat($1.timeIntervalSince($0)) * Self.pointsPerSecond }
        for pause in breaks { extents[index[pause.start]!] = breakExtent }
        for entry in entries.sorted(using: KeyPathComparator(\.interval.duration)) {
            let steps = index[entry.startedAt]! ..< index[entry.endedAt]!
            let extent = extents[steps].reduce(0, +)
            guard extent < minimumBar else { continue }
            for step in steps { extents[step] *= minimumBar / extent }
        }
        let offsets = extents.reduce(into: [CGFloat(0)]) { $0.append($0.last! + $1) }

        func span(_ interval: DateInterval) -> ClosedRange<CGFloat> {
            offsets[index[interval.start]!] ... offsets[index[interval.end]!]
        }
        self.dates = dates
        self.offsets = offsets
        self.breaks = breaks.map { Break(interval: $0, span: span($0)) }
        bars = zip(entries, lanes).map { entry, place in
            Bar(entry: entry, span: span(entry.interval), lane: place.lane, laneCount: laneCounts[place.group])
        }
    }

    /// The first and the last time, the time after each long break, and the
    /// full hours between them, as far as they have room.
    func ticks(spacing: CGFloat, calendar: Calendar = .current) -> [(date: Date, position: CGFloat)] {
        guard let first = dates.first, let last = dates.last else { return [] }
        let resumed = breaks.map { (date: $0.interval.end, position: $0.span.upperBound) }
        var ticks = [(date: first, position: CGFloat(0))] + resumed.filter { length - $0.position >= spacing }
        calendar.enumerateDates(
            startingAfter: first, matching: DateComponents(minute: 0), matchingPolicy: .nextTime
        ) { date, _, stop in
            guard let date, date < last else { return stop = true }
            let position = position(of: date)
            guard ticks.allSatisfy({ abs(position - $0.position) >= spacing }), length - position >= spacing,
                  breaks.contains(where: { $0.interval.start < date && date < $0.interval.end }) == false
            else { return }
            ticks.append((date, position))
        }
        if length >= spacing { ticks.append((last, length)) }
        return ticks.sorted(using: KeyPathComparator(\.position))
    }

    private func position(of date: Date) -> CGFloat {
        guard let next = dates.firstIndex(where: { $0 > date }), next > 0 else { return 0 }
        let step = DateInterval(start: dates[next - 1], end: dates[next])
        let share = CGFloat(date.timeIntervalSince(step.start) / step.duration)
        return offsets[next - 1] + share * (offsets[next] - offsets[next - 1])
    }
}
