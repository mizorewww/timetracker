import CoreGraphics
import Foundation

/// Assigns concurrent intervals to side-by-side lanes, grouping intervals that
/// transitively overlap so every item in a cluster shares the same lane count.
nonisolated struct TimelineLanePlacement: Equatable, Sendable {
    let lane: Int
    let laneCount: Int
    /// Those with the same number overlap, if only through others.
    let group: Int
}

nonisolated enum TimelineLaneAssigner {
    /// `intervals` must be sorted by `start` (ascending).
    /// Returns one placement per input interval plus the gaps between
    /// consecutive non-overlapping clusters.
    static func assign(_ intervals: [DateInterval]) -> (
        placements: [TimelineLanePlacement],
        clusterGaps: [DateInterval]
    ) {
        var rawLanes: [(lane: Int, group: Int)] = []
        rawLanes.reserveCapacity(intervals.count)
        var laneCounts: [Int] = []
        var clusterGaps: [DateInterval] = []
        var laneEnds: [Date] = []

        for interval in intervals {
            if laneEnds.allSatisfy({ $0 <= interval.start }) {
                if let end = laneEnds.max(), interval.start > end {
                    clusterGaps.append(DateInterval(start: end, end: interval.start))
                }
                laneEnds = []
                laneCounts.append(0)
            }
            let lane = laneEnds.firstIndex { $0 <= interval.start } ?? laneEnds.count
            if lane == laneEnds.count {
                laneEnds.append(interval.end)
            } else {
                laneEnds[lane] = interval.end
            }
            let groupIndex = laneCounts.count - 1
            laneCounts[groupIndex] = laneEnds.count
            rawLanes.append((lane, groupIndex))
        }

        let placements = rawLanes.map { TimelineLanePlacement(lane: $0.lane, laneCount: laneCounts[$0.group], group: $0.group) }
        return (placements, clusterGaps)
    }
}

/// Piecewise-linear monotonic axis mapping absolute `Date` values to vertical
/// points and back. Base segments scale evenly by `pointsPerSecond`; optional
/// compressed breaks shrink to a fixed extent, and short intervals stretch just
/// enough to meet their minimum extent while keeping timestamps aligned.
nonisolated struct TimelineElasticAxis: Equatable, Sendable {
    let dates: [Date]
    let offsets: [CGFloat]

    var length: CGFloat {
        offsets.last ?? 0
    }

    init(
        anchorDates: [Date],
        pointsPerSecond: CGFloat,
        compressedBreaks: [(interval: DateInterval, extent: CGFloat)] = [],
        minimumSpans: [(interval: DateInterval, minimumExtent: CGFloat)] = [],
        comparedGroups: [[DateInterval]] = []
    ) {
        let sortedDates = Set(anchorDates).sorted()
        guard sortedDates.count >= 2 else {
            dates = sortedDates
            offsets = sortedDates.isEmpty ? [] : [0]
            return
        }
        let index = Dictionary(uniqueKeysWithValues: zip(sortedDates, sortedDates.indices))
        var extents = zip(sortedDates, sortedDates.dropFirst()).map { start, end in
            CGFloat(end.timeIntervalSince(start)) * pointsPerSecond
        }
        for pause in compressedBreaks {
            if let startIndex = index[pause.interval.start],
               let endIndex = index[pause.interval.end],
               endIndex == startIndex + 1
            {
                extents[startIndex] = pause.extent
            }
        }
        for requirement in minimumSpans.sorted(by: { $0.interval.duration < $1.interval.duration }) {
            guard let startIndex = index[requirement.interval.start],
                  let endIndex = index[requirement.interval.end],
                  endIndex > startIndex
            else { continue }
            let steps = startIndex ..< endIndex
            let extent = extents[steps].reduce(0, +)
            guard extent > 0, extent < requirement.minimumExtent else { continue }
            let scale = requirement.minimumExtent / extent
            for step in steps {
                extents[step] *= scale
            }
        }
        // A longer one of a group is as high as every shorter one: it grows where that one is not.
        let pairs = comparedGroups.flatMap { group in
            group.flatMap { long in group.filter { $0.duration < long.duration }.map { (long, $0) } }
        }.compactMap { long, short -> (long: Range<Int>, short: Range<Int>)? in
            guard let start = index[long.start], let end = index[long.end], let from = index[short.start], let to = index[short.end] else { return nil }
            return (start ..< end, from ..< to)
        }
        // Seldom more than a few rounds.
        for _ in 0 ..< 20 {
            var isSettled = true
            for (long, short) in pairs {
                let missing = extents[short].reduce(0, +) - extents[long].reduce(0, +)
                guard missing > 0.5 else { continue }
                isSettled = false
                let steps = long.filter { short.contains($0) == false }
                let scale = 1 + missing / steps.reduce(0) { $0 + extents[$1] }
                for step in steps { extents[step] *= scale }
            }
            if isSettled { break }
        }
        dates = sortedDates
        offsets = extents.reduce(into: [CGFloat(0)]) { $0.append($0.last! + $1) }
    }

    func position(of date: Date) -> CGFloat {
        guard let first = dates.first, let last = dates.last else { return 0 }
        if date <= first { return offsets[0] }
        if date >= last { return offsets[offsets.count - 1] }
        // Binary search for the first date strictly greater than `date`.
        var low = 0
        var high = dates.count - 1
        while low < high {
            let mid = (low + high) / 2
            if dates[mid] <= date {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let upper = max(1, low)
        let start = dates[upper - 1]
        let end = dates[upper]
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return offsets[upper - 1] }
        let share = CGFloat(date.timeIntervalSince(start) / duration)
        return offsets[upper - 1] + share * (offsets[upper] - offsets[upper - 1])
    }

    func span(of interval: DateInterval) -> ClosedRange<CGFloat> {
        let lower = position(of: interval.start)
        let upper = max(lower, position(of: interval.end))
        return lower ... upper
    }

    /// Inverse mapping from a vertical point on the axis back to an absolute `Date`.
    func date(at y: CGFloat) -> Date {
        guard let first = dates.first, let last = dates.last else { return Date() }
        if y <= offsets[0] { return first }
        if y >= offsets[offsets.count - 1] { return last }
        var low = 0
        var high = offsets.count - 1
        while low < high {
            let mid = (low + high) / 2
            if offsets[mid] <= y {
                low = mid + 1
            } else {
                high = mid
            }
        }
        let upper = max(1, low)
        let span = offsets[upper] - offsets[upper - 1]
        guard span > 0 else { return dates[upper - 1] }
        let share = Double((y - offsets[upper - 1]) / span)
        let duration = dates[upper].timeIntervalSince(dates[upper - 1])
        return dates[upper - 1].addingTimeInterval(share * duration)
    }
}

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
    private let axis: TimelineElasticAxis

    var length: CGFloat {
        axis.length
    }

    /// `entries` are in the order of their starts.
    init(entries: [AnalyticsTimelineEntry], minimumBar: CGFloat, breakExtent: CGFloat) {
        let (placements, clusterGaps) = TimelineLaneAssigner.assign(entries.map(\.interval))
        let breakIntervals = clusterGaps.filter { $0.duration > Self.longestEvenBreak }

        let anchorDates = entries.flatMap { [$0.startedAt, $0.endedAt] }
        let axis = TimelineElasticAxis(
            anchorDates: anchorDates,
            pointsPerSecond: Self.pointsPerSecond,
            compressedBreaks: breakIntervals.map { ($0, breakExtent) },
            minimumSpans: entries.map { ($0.interval, minimumBar) }
        )
        self.axis = axis
        breaks = breakIntervals.map { Break(interval: $0, span: axis.span(of: $0)) }
        bars = zip(entries, placements).map { entry, place in
            Bar(entry: entry, span: axis.span(of: entry.interval), lane: place.lane, laneCount: place.laneCount)
        }
    }

    /// The first and the last time, the time after each long break, and the
    /// full hours between them, as far as they have room.
    func ticks(spacing: CGFloat, calendar: Calendar = .current) -> [(date: Date, position: CGFloat)] {
        guard let first = axis.dates.first, let last = axis.dates.last else { return [] }
        let resumed = breaks.map { (date: $0.interval.end, position: $0.span.upperBound) }
        var ticks = [(date: first, position: CGFloat(0))] + resumed.filter { length - $0.position >= spacing }
        calendar.enumerateDates(
            startingAfter: first, matching: DateComponents(minute: 0), matchingPolicy: .nextTime
        ) { date, _, stop in
            guard let date, date < last else { return stop = true }
            let position = axis.position(of: date)
            guard ticks.allSatisfy({ abs(position - $0.position) >= spacing }), length - position >= spacing,
                  breaks.contains(where: { $0.interval.start < date && date < $0.interval.end }) == false
            else { return }
            ticks.append((date, position))
        }
        if length >= spacing { ticks.append((last, length)) }
        return ticks.sorted(using: KeyPathComparator(\.position))
    }
}
