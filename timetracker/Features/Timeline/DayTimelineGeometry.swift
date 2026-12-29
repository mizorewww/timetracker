import CoreGraphics
import Foundation

nonisolated enum TimelineDayRelation: Equatable, Sendable {
    case past, today, future

    init(day: Date, today: Date, calendar: Calendar = .current) {
        let (d, t) = (calendar.startOfDay(for: day), calendar.startOfDay(for: today))
        self = d < t ? .past : (d > t ? .future : .today)
    }
}

nonisolated enum DayTimelineColumnMode: Equatable, Sendable { case both, planOnly, actualOnly }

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
        let connectsToNext: Bool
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
        dayInterval: DateInterval, now: Date, dayRelation: TimelineDayRelation,
        planItems: [(id: UUID, interval: DateInterval)], actualItems: [(id: UUID, interval: DateInterval)],
        planColumnWidth: CGFloat, minimumRowHeight: CGFloat, conflictMinimumRowHeight: CGFloat, nowTickAvoidance: CGFloat
    ) {
        self.dayInterval = dayInterval
        let plans: [(id: UUID, full: DateInterval, clipped: DateInterval)] = planItems.compactMap { id, full in
            let (s, e) = (max(full.start, dayInterval.start), min(full.end, dayInterval.end))
            return e > s ? (id, full, DateInterval(start: s, end: e)) : nil
        }
        .sorted { ($0.clipped.start, $0.clipped.end, $0.id) < ($1.clipped.start, $1.clipped.end, $1.id) }
        let actuals = dayRelation == .future ? [] : actualItems.sorted { ($0.interval.start, $0.interval.end, $0.id) < ($1.interval.start, $1.interval.end, $1.id) }

        let (planLanes, planClusterGaps) = TimelineLaneAssigner.assign(plans.map(\.clipped))
        let (actualLanes, _) = TimelineLaneAssigner.assign(actuals.map(\.interval))
        let narrow = planLanes.map { $0.laneCount > 1 && (planColumnWidth / CGFloat($0.laneCount)) < Self.narrowLaneWidthThreshold }

        let axis = TimelineElasticAxis(
            anchorDates: [dayInterval.start, dayInterval.end] + plans.flatMap { [$0.clipped.start, $0.clipped.end] } + actuals.flatMap { [$0.interval.start, $0.interval.end] },
            pointsPerSecond: Self.pointsPerSecond,
            minimumSpans: zip(plans, narrow).map { ($0.clipped, $1 ? conflictMinimumRowHeight : minimumRowHeight) } + actuals.map { ($0.interval, minimumRowHeight) }
        )
        self.axis = axis

        planPlacements = plans.indices.map { i in
            let (item, place, isNarrow) = (plans[i], planLanes[i], narrow[i])
            let span = axis.span(of: item.clipped)
            let spanH = span.upperBound - span.lowerBound
            let natural = CGFloat(item.clipped.duration) * Self.pointsPerSecond
            let capH = max(Self.minimumCapsuleHeight, natural < (isNarrow ? conflictMinimumRowHeight : minimumRowHeight) ? min(natural, spanH) : spanH)
            let connects = place.laneCount == 1 && i + 1 < plans.count && planLanes[i + 1].laneCount == 1 && plans[i + 1].clipped.start.timeIntervalSince(item.clipped.end) < 1
            return PlanPlacement(id: item.id, fullInterval: item.full, span: span, lane: place.lane, laneCount: place.laneCount, capsuleHeight: capH, isNarrowConflict: isNarrow, connectsToNext: connects)
        }
        actualPlacements = zip(actuals, actualLanes).map { ActualPlacement(id: $0.id, interval: $0.interval, span: axis.span(of: $0.interval), lane: $1.lane, laneCount: $1.laneCount) }

        let clampedNow = (dayRelation == .today && dayInterval.contains(now)) ? now : nil
        let nowY = clampedNow.map(axis.position(of:))
        nowLineY = nowY

        func gap(_ start: Date, _ end: Date, showsLabel: Bool = true) -> GapPlacement {
            let interval = DateInterval(start: start, end: end)
            return GapPlacement(interval: interval, span: axis.span(of: interval), showsLabel: showsLabel && interval.duration >= 60)
        }

        var pGaps = (plans.first?.clipped.start).flatMap { first in clampedNow.flatMap { first.timeIntervalSince($0) >= 60 ? [gap($0, first)] : nil } } ?? []
        for g in planClusterGaps {
            pGaps.append(contentsOf: clampedNow.flatMap { g.start < $0 && $0 < g.end ? [gap(g.start, $0, showsLabel: false), gap($0, g.end)] : nil } ?? [gap(g.start, g.end)])
        }
        planGaps = pGaps

        var uGaps: [GapPlacement] = []
        if dayRelation != .future {
            let pastEnd = dayRelation == .today ? min(now, dayInterval.end) : dayInterval.end
            var cursor = dayInterval.start
            for block in Self.mergedIntervals(actuals.compactMap {
                let (s, e) = (max($0.interval.start, dayInterval.start), min($0.interval.end, pastEnd))
                return e > s ? DateInterval(start: s, end: e) : nil
            }) {
                if block.start.timeIntervalSince(cursor) >= 60 { uGaps.append(gap(cursor, block.start)) }
                cursor = max(cursor, block.end)
            }
            if pastEnd.timeIntervalSince(cursor) >= 60 { uGaps.append(gap(cursor, pastEnd)) }
        }
        untrackedGaps = uGaps

        axisLines = stride(from: dayInterval.start, to: dayInterval.end, by: 3600).map { d in
            let y = axis.position(of: d)
            return AxisLine(date: d, y: y, isNow: false, hidesLabel: nowY.map { abs(y - $0) < nowTickAvoidance } ?? false)
        } + (clampedNow.flatMap { n in nowY.map { [AxisLine(date: n, y: $0, isNow: true, hidesLabel: false)] } } ?? [])
    }

    func hasPlanConflict(for candidate: DateInterval, ignoringLineID: UUID? = nil) -> Bool {
        planPlacements.contains { $0.id != ignoringLineID && $0.fullInterval.start < candidate.end && candidate.start < $0.fullInterval.end }
    }

    func suggestedStartForTap(at tappedDate: Date) -> Date {
        let t = min(max(tappedDate, dayInterval.start), dayInterval.end)
        let start = max(dayInterval.start, planPlacements.filter { $0.fullInterval.end <= t }.map(\.fullInterval.end).max() ?? dayInterval.start)
        let end = min(dayInterval.end, planPlacements.filter { $0.fullInterval.start >= t }.map(\.fullInterval.start).min() ?? dayInterval.end)
        guard end.timeIntervalSince(start) >= 900 else { return start }
        let snapped = TimelineDateMath.snapped(t, within: dayInterval, stepMinutes: 15)
        if snapped >= start, snapped < end { return snapped }
        let candidate = snapped < start
            ? TimelineDateMath.snappedUp(start, stepMinutes: 15)
            : Date(timeIntervalSinceReferenceDate: floor((end.timeIntervalSinceReferenceDate - 1) / 900) * 900)
        return candidate >= start && candidate < end ? candidate : start
    }

    func resizedInterval(initial: DateInterval, movesStart: Bool, dy: CGFloat) -> DateInterval {
        let step = TimeInterval(TimelineDateMath.snapStepMinutes * 60)
        let minDur = TimeInterval(TimelineDateMath.minimumBlockMinutes * 60)
        let steps = Int(((dy / Self.pointsPerHour) * 60 / Double(TimelineDateMath.snapStepMinutes)).rounded())
        func shift(_ base: Date, into bounds: ClosedRange<Date>) -> Date {
            let moved = steps == 0 ? base : Date(timeIntervalSinceReferenceDate: (base.addingTimeInterval(Double(steps) * step).timeIntervalSinceReferenceDate / step).rounded() * step)
            return min(max(moved, bounds.lowerBound), bounds.upperBound)
        }
        return movesStart
            ? DateInterval(start: shift(initial.start, into: dayInterval.start ... min(initial.end.addingTimeInterval(-minDur), dayInterval.end.addingTimeInterval(-minDur))), end: initial.end)
            : DateInterval(start: initial.start, end: shift(initial.end, into: max(initial.start.addingTimeInterval(minDur), dayInterval.start.addingTimeInterval(minDur)) ... dayInterval.end))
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

nonisolated struct DayTimelineColumnMetrics: Equatable, Sendable {
    struct Span: Equatable, Sendable { let x, width: CGFloat }

    let gutterWidth: CGFloat
    let mode: DayTimelineColumnMode
    let plan: Span?
    let actual: Span?
    let dividerX: CGFloat?

    /// Records of the same time get a lane each that a finger can hit, up to half of the width.
    init(totalWidth: CGFloat, gutterWidth: CGFloat, mode: DayTimelineColumnMode, actualLanes: Int) {
        self.gutterWidth = gutterWidth
        self.mode = mode
        let contentW = totalWidth - gutterWidth - 8
        let usable = contentW - 8
        let actualW = min(max(usable * 0.36, CGFloat(actualLanes) * Theme.minimumTarget), usable * 0.5)
        let planW = (usable - actualW).rounded(.down)
        plan = contentW > 0 && mode != .actualOnly ? Span(x: gutterWidth, width: mode == .both ? planW : contentW) : nil
        actual = contentW > 0 && mode != .planOnly ? Span(x: mode == .both ? (gutterWidth + planW + 8) : gutterWidth, width: mode == .both ? (usable - planW) : contentW) : nil
        dividerX = contentW > 0 && mode == .both ? (gutterWidth + planW + 4) : nil
    }
}
