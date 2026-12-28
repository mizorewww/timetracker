import CoreGraphics
import Foundation

/// Relation of a displayed calendar day to today.
nonisolated enum TimelineDayRelation: Equatable, Sendable {
    case past
    case today
    case future

    init(day: Date, today: Date, calendar: Calendar = .current) {
        let dayStart = calendar.startOfDay(for: day)
        let todayStart = calendar.startOfDay(for: today)
        if dayStart < todayStart { self = .past }
        else if dayStart > todayStart { self = .future }
        else { self = .today }
    }
}

/// Pure geometry for one day's two-column timeline (Plan + Actual), reusing
/// `TimelineLaneAssigner` and `TimelineElasticAxis` from `TimelineLayout.swift`.
nonisolated struct DayTimelineGeometry: Equatable, Sendable {
    static let pointsPerHour: CGFloat = 88
    static let pointsPerSecond: CGFloat = pointsPerHour / 3600
    static let minimumCapsuleHeight: CGFloat = 6
    static let capsuleIconThresholdHeight: CGFloat = 22

    struct PlanInput: Equatable, Sendable {
        let id: UUID
        let fullInterval: DateInterval
        let clippedInterval: DateInterval
    }

    struct ActualInput: Equatable, Sendable {
        let id: UUID
        let interval: DateInterval
    }

    struct PlanPlacement: Equatable, Sendable {
        let id: UUID
        let fullInterval: DateInterval
        let clippedInterval: DateInterval
        let span: ClosedRange<CGFloat>
        let lane: Int
        let laneCount: Int
        let capsuleHeight: CGFloat

        var isConflicting: Bool { laneCount > 1 }
    }

    struct ActualPlacement: Equatable, Sendable {
        let id: UUID
        let interval: DateInterval
        let span: ClosedRange<CGFloat>
        let lane: Int
        let laneCount: Int
    }

    struct GapPlacement: Equatable, Sendable {
        let interval: DateInterval
        let span: ClosedRange<CGFloat>
        let showsLabel: Bool
    }

    struct HourTick: Equatable, Sendable {
        let date: Date
        let y: CGFloat
        let isHiddenByNowLine: Bool
    }

    let dayInterval: DateInterval
    let dayRelation: TimelineDayRelation
    let axis: TimelineElasticAxis
    let planPlacements: [PlanPlacement]
    let actualPlacements: [ActualPlacement]
    let planGaps: [GapPlacement]
    let untrackedGaps: [GapPlacement]
    let hourTicks: [HourTick]
    let nowLineY: CGFloat?

    var contentHeight: CGFloat { axis.length }
    var showsActualColumn: Bool { dayRelation != .future }

    init(
        dayInterval: DateInterval,
        now: Date,
        dayRelation: TimelineDayRelation,
        planItems: [PlanInput],
        actualItems: [ActualInput],
        minimumRowHeight: CGFloat,
        nowTickAvoidance: CGFloat = 18
    ) {
        self.dayInterval = dayInterval
        self.dayRelation = dayRelation

        let sortedPlans = planItems.sorted {
            ($0.clippedInterval.start, $0.clippedInterval.end, $0.id)
                < ($1.clippedInterval.start, $1.clippedInterval.end, $1.id)
        }
        let sortedActuals = dayRelation == .future ? [] : actualItems.sorted {
            ($0.interval.start, $0.interval.end, $0.id)
                < ($1.interval.start, $1.interval.end, $1.id)
        }

        let (planLanes, planClusterGaps) = TimelineLaneAssigner.assign(sortedPlans.map(\.clippedInterval))
        let (actualLanes, _) = TimelineLaneAssigner.assign(sortedActuals.map(\.interval))

        let anchors = [dayInterval.start, dayInterval.end]
            + sortedPlans.flatMap { [$0.clippedInterval.start, $0.clippedInterval.end] }
            + sortedActuals.flatMap { [$0.interval.start, $0.interval.end] }
        let minimumSpans = (sortedPlans.map(\.clippedInterval) + sortedActuals.map(\.interval))
            .map { ($0, minimumRowHeight) }

        let axis = TimelineElasticAxis(
            anchorDates: anchors,
            pointsPerSecond: Self.pointsPerSecond,
            minimumSpans: minimumSpans
        )
        self.axis = axis

        planPlacements = zip(sortedPlans, planLanes).map { item, place in
            let span = axis.span(of: item.clippedInterval)
            let spanHeight = span.upperBound - span.lowerBound
            let natural = CGFloat(item.clippedInterval.duration) * Self.pointsPerSecond
            let capsuleHeight = natural < minimumRowHeight
                ? max(Self.minimumCapsuleHeight, min(natural, spanHeight))
                : max(Self.minimumCapsuleHeight, spanHeight)
            return PlanPlacement(
                id: item.id,
                fullInterval: item.fullInterval,
                clippedInterval: item.clippedInterval,
                span: span,
                lane: place.lane,
                laneCount: place.laneCount,
                capsuleHeight: capsuleHeight
            )
        }

        actualPlacements = zip(sortedActuals, actualLanes).map { item, place in
            ActualPlacement(
                id: item.id,
                interval: item.interval,
                span: axis.span(of: item.interval),
                lane: place.lane,
                laneCount: place.laneCount
            )
        }

        let clampedNow = (dayRelation == .today && dayInterval.contains(now)) ? now : nil
        let nowY = clampedNow.map(axis.position(of:))
        nowLineY = nowY

        func makeGap(_ start: Date, _ end: Date, showsLabel: Bool = true) -> GapPlacement {
            let interval = DateInterval(start: start, end: end)
            return GapPlacement(interval: interval, span: axis.span(of: interval), showsLabel: showsLabel && interval.duration >= 60)
        }

        // Plan gaps: between clusters, plus from `now` to the next block on Today.
        var builtPlanGaps: [GapPlacement] = []
        if let firstStart = sortedPlans.first?.clippedInterval.start, let clampedNow, firstStart.timeIntervalSince(clampedNow) >= 60 {
            builtPlanGaps.append(makeGap(clampedNow, firstStart))
        }
        for gap in planClusterGaps {
            if let clampedNow, gap.start < clampedNow, clampedNow < gap.end {
                builtPlanGaps.append(makeGap(gap.start, clampedNow, showsLabel: false))
                builtPlanGaps.append(makeGap(clampedNow, gap.end))
            } else {
                builtPlanGaps.append(makeGap(gap.start, gap.end))
            }
        }
        planGaps = builtPlanGaps

        // Untracked gaps in Actual column for elapsed time only.
        if dayRelation == .future {
            untrackedGaps = []
        } else {
            let pastEnd = dayRelation == .today ? min(now, dayInterval.end) : dayInterval.end
            let covered = Self.mergedIntervals(sortedActuals.compactMap {
                let s = max($0.interval.start, dayInterval.start), e = min($0.interval.end, pastEnd)
                return e > s ? DateInterval(start: s, end: e) : nil
            })
            var gaps: [GapPlacement] = []
            var cursor = dayInterval.start
            for block in covered {
                if block.start.timeIntervalSince(cursor) >= 60 { gaps.append(makeGap(cursor, block.start)) }
                cursor = max(cursor, block.end)
            }
            if pastEnd.timeIntervalSince(cursor) >= 60 { gaps.append(makeGap(cursor, pastEnd)) }
            untrackedGaps = gaps
        }

        hourTicks = stride(from: dayInterval.start, to: dayInterval.end, by: 3600).map { tickDate in
            let y = axis.position(of: tickDate)
            let hidden = nowY.map { abs(y - $0) < nowTickAvoidance } ?? false
            return HourTick(date: tickDate, y: y, isHiddenByNowLine: hidden)
        }
    }

    func position(of date: Date) -> CGFloat { axis.position(of: date) }
    func date(at y: CGFloat) -> Date { axis.date(at: y) }

    func hasPlanConflict(for candidate: DateInterval, ignoringLineID: UUID? = nil) -> Bool {
        planPlacements.contains {
            $0.id != ignoringLineID
                && $0.fullInterval.start < candidate.end
                && candidate.start < $0.fullInterval.end
        }
    }

    static func firstFreeSlot(
        durationMinutes: Int,
        earliestStart: Date,
        within dayInterval: DateInterval,
        busyIntervals: [DateInterval]
    ) -> Date? {
        let duration = TimeInterval(max(TimelineDateMath.minimumBlockMinutes, durationMinutes) * 60)
        var candidate = max(dayInterval.start, TimelineDateMath.snappedUp(earliestStart))
        for busy in mergedIntervals(busyIntervals) where busy.end > candidate {
            if candidate.addingTimeInterval(duration) <= busy.start { break }
            candidate = max(candidate, TimelineDateMath.snappedUp(busy.end))
        }
        return candidate.addingTimeInterval(duration) <= dayInterval.end ? candidate : nil
    }

    private static func mergedIntervals(_ intervals: [DateInterval]) -> [DateInterval] {
        var merged: [DateInterval] = []
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(interval)
            }
        }
        return merged
    }
}

/// Shared horizontal column geometry (~64% Plan / ~36% Actual when showing Actual).
nonisolated struct DayTimelineColumnMetrics: Equatable, Sendable {
    let totalWidth: CGFloat
    let gutterWidth: CGFloat
    let showsActualColumn: Bool
    let planFrameX: CGFloat
    let planWidth: CGFloat
    let dividerX: CGFloat?
    let actualFrameX: CGFloat?
    let actualWidth: CGFloat?

    init(totalWidth: CGFloat, gutterWidth: CGFloat, showsActualColumn: Bool) {
        self.totalWidth = totalWidth
        self.gutterWidth = gutterWidth
        self.showsActualColumn = showsActualColumn
        let contentWidth = max(120, totalWidth - gutterWidth - 8)
        planFrameX = gutterWidth

        if showsActualColumn {
            let columnGap: CGFloat = 8
            let usable = max(100, contentWidth - columnGap)
            let plan = (usable * 0.64).rounded(.down)
            planWidth = plan
            dividerX = gutterWidth + plan + columnGap / 2
            actualFrameX = gutterWidth + plan + columnGap
            actualWidth = max(44, usable - plan)
        } else {
            planWidth = contentWidth
            dividerX = nil
            actualFrameX = nil
            actualWidth = nil
        }
    }
}
