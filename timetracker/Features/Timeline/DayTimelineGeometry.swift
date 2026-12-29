import CoreGraphics
import Foundation

nonisolated enum TimelineDayRelation: Equatable, Sendable {
    case past, today, future

    init(day: Date, today: Date, calendar: Calendar = .current) {
        let d = calendar.startOfDay(for: day)
        let t = calendar.startOfDay(for: today)
        self = d < t ? .past : (d > t ? .future : .today)
    }
}

nonisolated enum DayTimelineColumnMode: Equatable, Sendable {
    case both, planOnly, actualOnly
}

/// Pure geometry for one day's timeline, reusing `TimelineLaneAssigner` and
/// `TimelineElasticAxis` from `TimelineLayout.swift`.
nonisolated struct DayTimelineGeometry: Equatable, Sendable {
    static let pointsPerHour: CGFloat = 88
    static let pointsPerSecond: CGFloat = pointsPerHour / 3600
    static let minimumCapsuleHeight: CGFloat = 6
    static let capsuleIconThresholdHeight: CGFloat = 22
    static let narrowLaneWidthThreshold: CGFloat = 164

    struct PlanPlacement: Equatable, Sendable {
        let id: UUID
        let fullInterval: DateInterval
        let span: ClosedRange<CGFloat>
        let lane: Int
        let laneCount: Int
        let capsuleHeight: CGFloat
        let isNarrowConflict: Bool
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

    struct AxisLine: Equatable, Sendable {
        let date: Date
        let y: CGFloat
        let isNow: Bool
        let hidesLabel: Bool
    }

    let dayInterval: DateInterval
    let axis: TimelineElasticAxis
    let planPlacements: [PlanPlacement]
    let actualPlacements: [ActualPlacement]
    let planGaps: [GapPlacement]
    let untrackedGaps: [GapPlacement]
    let axisLines: [AxisLine]
    let nowLineY: CGFloat?

    var contentHeight: CGFloat { axis.length }

    init(
        dayInterval: DateInterval,
        now: Date,
        dayRelation: TimelineDayRelation,
        planItems: [(id: UUID, interval: DateInterval)],
        actualItems: [(id: UUID, interval: DateInterval)],
        planColumnWidth: CGFloat,
        minimumRowHeight: CGFloat,
        conflictMinimumRowHeight: CGFloat,
        nowTickAvoidance: CGFloat
    ) {
        self.dayInterval = dayInterval
        let sortedPlans: [(id: UUID, full: DateInterval, clipped: DateInterval)] = planItems.compactMap { id, full in
            let s = max(full.start, dayInterval.start)
            let e = min(full.end, dayInterval.end)
            return e > s ? (id, full, DateInterval(start: s, end: e)) : nil
        }
        .sorted { ($0.clipped.start, $0.clipped.end, $0.id) < ($1.clipped.start, $1.clipped.end, $1.id) }
        let sortedActuals = dayRelation == .future ? [] : actualItems.sorted { ($0.interval.start, $0.interval.end, $0.id) < ($1.interval.start, $1.interval.end, $1.id) }

        let (planLanes, planClusterGaps) = TimelineLaneAssigner.assign(sortedPlans.map(\.clipped))
        let (actualLanes, _) = TimelineLaneAssigner.assign(sortedActuals.map(\.interval))
        let narrow = planLanes.map { $0.laneCount > 1 && (planColumnWidth / CGFloat($0.laneCount)) < Self.narrowLaneWidthThreshold }

        let anchors = [dayInterval.start, dayInterval.end]
            + sortedPlans.flatMap { [$0.clipped.start, $0.clipped.end] }
            + sortedActuals.flatMap { [$0.interval.start, $0.interval.end] }
        let minSpans = zip(sortedPlans, narrow).map { ($0.clipped, $1 ? conflictMinimumRowHeight : minimumRowHeight) }
            + sortedActuals.map { ($0.interval, minimumRowHeight) }
        let axis = TimelineElasticAxis(anchorDates: anchors, pointsPerSecond: Self.pointsPerSecond, minimumSpans: minSpans)
        self.axis = axis

        planPlacements = zip(zip(sortedPlans, planLanes), narrow).map { pair, isNarrow in
            let (item, place) = pair
            let span = axis.span(of: item.clipped)
            let spanH = span.upperBound - span.lowerBound
            let natural = CGFloat(item.clipped.duration) * Self.pointsPerSecond
            let capH = max(Self.minimumCapsuleHeight, natural < (isNarrow ? conflictMinimumRowHeight : minimumRowHeight) ? min(natural, spanH) : spanH)
            return PlanPlacement(id: item.id, fullInterval: item.full, span: span, lane: place.lane, laneCount: place.laneCount, capsuleHeight: capH, isNarrowConflict: isNarrow)
        }
        actualPlacements = zip(sortedActuals, actualLanes).map {
            ActualPlacement(id: $0.id, interval: $0.interval, span: axis.span(of: $0.interval), lane: $1.lane, laneCount: $1.laneCount)
        }

        let clampedNow = (dayRelation == .today && dayInterval.contains(now)) ? now : nil
        let nowY = clampedNow.map(axis.position(of:))
        nowLineY = nowY

        func gap(_ start: Date, _ end: Date, showsLabel: Bool = true) -> GapPlacement {
            let interval = DateInterval(start: start, end: end)
            return GapPlacement(interval: interval, span: axis.span(of: interval), showsLabel: showsLabel && interval.duration >= 60)
        }

        var pGaps: [GapPlacement] = []
        if let first = sortedPlans.first?.clipped.start, let clampedNow, first.timeIntervalSince(clampedNow) >= 60 { pGaps.append(gap(clampedNow, first)) }
        for g in planClusterGaps {
            pGaps.append(contentsOf: clampedNow.flatMap { g.start < $0 && $0 < g.end ? [gap(g.start, $0, showsLabel: false), gap($0, g.end)] : nil } ?? [gap(g.start, g.end)])
        }
        planGaps = pGaps

        var uGaps: [GapPlacement] = []
        if dayRelation != .future {
            let pastEnd = dayRelation == .today ? min(now, dayInterval.end) : dayInterval.end
            let covered = Self.mergedIntervals(sortedActuals.compactMap {
                let s = max($0.interval.start, dayInterval.start)
                let e = min($0.interval.end, pastEnd)
                return e > s ? DateInterval(start: s, end: e) : nil
            })
            var cursor = dayInterval.start
            for block in covered {
                if block.start.timeIntervalSince(cursor) >= 60 { uGaps.append(gap(cursor, block.start)) }
                cursor = max(cursor, block.end)
            }
            if pastEnd.timeIntervalSince(cursor) >= 60 { uGaps.append(gap(cursor, pastEnd)) }
        }
        untrackedGaps = uGaps

        var lines = stride(from: dayInterval.start, to: dayInterval.end, by: 3600).map { tickDate in
            let y = axis.position(of: tickDate)
            return AxisLine(date: tickDate, y: y, isNow: false, hidesLabel: nowY.map { abs(y - $0) < nowTickAvoidance } ?? false)
        }
        if let clampedNow, let nowY { lines.append(AxisLine(date: clampedNow, y: nowY, isNow: true, hidesLabel: false)) }
        axisLines = lines
    }

    func hasPlanConflict(for candidate: DateInterval, ignoringLineID: UUID? = nil) -> Bool {
        planPlacements.contains { $0.id != ignoringLineID && $0.fullInterval.start < candidate.end && candidate.start < $0.fullInterval.end }
    }

    static func firstFreeSlot(durationMinutes: Int, earliestStart: Date, within dayInterval: DateInterval, busyIntervals: [DateInterval]) -> Date? {
        let duration = TimeInterval(max(TimelineDateMath.minimumBlockMinutes, durationMinutes) * 60)
        var candidate = max(dayInterval.start, TimelineDateMath.snappedUp(earliestStart))
        for busy in mergedIntervals(busyIntervals) where busy.end > candidate {
            if candidate.addingTimeInterval(duration) <= busy.start { break }
            candidate = max(candidate, TimelineDateMath.snappedUp(busy.end))
        }
        return candidate.addingTimeInterval(duration) <= dayInterval.end ? candidate : nil
    }

    private static func mergedIntervals(_ intervals: [DateInterval]) -> [DateInterval] {
        intervals.sorted { $0.start < $1.start }.reduce(into: []) { merged, next in
            if let last = merged.last, next.start <= last.end {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, next.end))
            } else {
                merged.append(next)
            }
        }
    }
}

/// Shared horizontal column geometry (~64% Plan / ~36% Actual side-by-side, or single full-width column).
nonisolated struct DayTimelineColumnMetrics: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        let x: CGFloat
        let width: CGFloat
    }

    let gutterWidth: CGFloat
    let mode: DayTimelineColumnMode
    let plan: Span?
    let actual: Span?
    let dividerX: CGFloat?

    init(totalWidth: CGFloat, gutterWidth: CGFloat, mode: DayTimelineColumnMode) {
        self.gutterWidth = gutterWidth
        self.mode = mode
        let contentW = max(120, totalWidth - gutterWidth - 8)
        let usable = max(100, contentW - 8)
        let planW = (usable * 0.64).rounded(.down)
        plan = mode == .actualOnly ? nil : Span(x: gutterWidth, width: mode == .both ? planW : contentW)
        actual = mode == .planOnly ? nil : Span(x: mode == .both ? (gutterWidth + planW + 8) : gutterWidth, width: mode == .both ? (usable - planW) : contentW)
        dividerX = mode == .both ? (gutterWidth + planW + 4) : nil
    }
}
