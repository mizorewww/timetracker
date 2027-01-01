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

/// Pure geometry for one day's timeline, using `TimelineElasticAxis` as the
/// sole conversion between time and vertical points.
nonisolated struct DayTimelineGeometry: Equatable, Sendable {
    static let pointsPerHour: CGFloat = 88
    static let pointsPerSecond: CGFloat = pointsPerHour / 3600
    static let narrowLaneWidthThreshold: CGFloat = 240

    struct PlanPlacement: Equatable, Sendable {
        let id: UUID
        let fullInterval: DateInterval
        let span: ClosedRange<CGFloat>
        let lane, laneCount: Int
        let isNarrowConflict: Bool
    }

    struct ActualPlacement: Equatable, Sendable {
        let id: UUID
        let interval: DateInterval
        let span: ClosedRange<CGFloat>
        let lane, laneCount: Int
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
        planItems: [(id: UUID, interval: DateInterval, extraLines: Int, extraLinesBeside: Int)], actualItems: [(id: UUID, interval: DateInterval, minimumHeight: CGFloat)],
        planColumnWidth: CGFloat, minimumRowHeight: CGFloat, extraLineHeight: CGFloat,
        conflictMinimumRowHeight: (_ lanes: Int, _ extraLines: Int) -> CGFloat, nowTickAvoidance: CGFloat
    ) {
        self.dayInterval = dayInterval
        let plans: [(id: UUID, full: DateInterval, clipped: DateInterval, extraLines: Int, extraLinesBeside: Int)] = planItems.compactMap { id, full, extraLines, extraLinesBeside in
            let (s, e) = (max(full.start, dayInterval.start), min(full.end, dayInterval.end))
            return e > s ? (id, full, DateInterval(start: s, end: e), extraLines, extraLinesBeside) : nil
        }
        .sorted { ($0.clipped.start, $0.clipped.end, $0.id) < ($1.clipped.start, $1.clipped.end, $1.id) }
        let actuals = dayRelation == .future ? [] : actualItems.sorted { ($0.interval.start, $0.interval.end, $0.id) < ($1.interval.start, $1.interval.end, $1.id) }

        let (planLanes, planClusterGaps) = TimelineLaneAssigner.assign(plans.map(\.clipped))
        let (actualLanes, _) = TimelineLaneAssigner.assign(actuals.map(\.interval))
        let narrow = planLanes.map { $0.laneCount > 1 && (planColumnWidth / CGFloat($0.laneCount)) < Self.narrowLaneWidthThreshold }

        var untracked: [DateInterval] = []
        if dayRelation != .future {
            let pastEnd = dayRelation == .today ? min(now, dayInterval.end) : dayInterval.end
            var cursor = dayInterval.start
            for block in Self.mergedIntervals(actuals.compactMap {
                let (s, e) = (max($0.interval.start, dayInterval.start), min($0.interval.end, pastEnd))
                return e > s ? DateInterval(start: s, end: e) : nil
            }) + [DateInterval(start: pastEnd, duration: 0)] {
                if block.start.timeIntervalSince(cursor) >= 60 { untracked.append(DateInterval(start: cursor, end: block.start)) }
                cursor = max(cursor, block.end)
            }
        }

        let axis = TimelineElasticAxis(
            anchorDates: [dayInterval.start, dayInterval.end] + plans.flatMap { [$0.clipped.start, $0.clipped.end] } + actuals.flatMap { [$0.interval.start, $0.interval.end] },
            pointsPerSecond: Self.pointsPerSecond,
            minimumSpans: plans.indices.map { i in
                (plans[i].clipped, narrow[i]
                    ? conflictMinimumRowHeight(planLanes[i].laneCount, plans[i].extraLinesBeside)
                    : minimumRowHeight + CGFloat(plans[i].extraLines) * extraLineHeight)
            } + actuals.map { ($0.interval, $0.minimumHeight) }
                // One worth filling in is as high as a finger, and says what it is.
                + untracked.filter { $0.duration >= TimeInterval(TimelineDateMath.minimumBlockMinutes * 60) }.map { ($0, Theme.minimumTarget) },
            comparedGroups: Dictionary(grouping: plans.indices) { planLanes[$0].group }.values.map { $0.map { plans[$0].clipped } }
        )
        self.axis = axis

        planPlacements = plans.indices.map { i in
            let (item, place) = (plans[i], planLanes[i])
            return PlanPlacement(id: item.id, fullInterval: item.full, span: axis.span(of: item.clipped), lane: place.lane, laneCount: place.laneCount, isNarrowConflict: narrow[i])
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

        untrackedGaps = untracked.map { gap($0.start, $0.end) }

        axisLines = stride(from: dayInterval.start, to: dayInterval.end, by: 3600).map { d in
            let y = axis.position(of: d)
            return AxisLine(date: d, y: y, isNow: false, hidesLabel: nowY.map { abs(y - $0) < nowTickAvoidance } ?? false)
        } + (clampedNow.flatMap { n in nowY.map { [AxisLine(date: n, y: $0, isNow: true, hidesLabel: false)] } } ?? [])
    }

    func hasPlanConflict(for candidate: DateInterval, ignoringLineID: UUID? = nil) -> Bool {
        planPlacements.contains { $0.id != ignoringLineID && $0.fullInterval.start < candidate.end && candidate.start < $0.fullInterval.end }
    }

    func suggestedTapSlot(at tappedDate: Date) -> (startsAt: Date, defaultMinutes: Int) {
        let t = min(max(tappedDate, dayInterval.start), dayInterval.end)
        let start = max(dayInterval.start, planPlacements.filter { $0.fullInterval.end <= t }.map(\.fullInterval.end).max() ?? dayInterval.start)
        let end = min(dayInterval.end, planPlacements.filter { $0.fullInterval.start >= t }.map(\.fullInterval.start).min() ?? dayInterval.end)
        var startsAt = start
        if end.timeIntervalSince(start) >= 900 {
            let snapped = TimelineDateMath.snapped(t, within: dayInterval, stepMinutes: 15)
            let candidate = snapped < start
                ? TimelineDateMath.snappedUp(start, stepMinutes: 15)
                : (snapped >= end ? Date(timeIntervalSinceReferenceDate: floor((end.timeIntervalSinceReferenceDate - 1) / 900) * 900) : snapped)
            if candidate >= start, candidate < end { startsAt = candidate }
        }
        let floored = Int(floor(max(0, end.timeIntervalSince(startsAt)) / 300)) * 5
        return (startsAt, min(TimelineDateMath.defaultBlockMinutes, max(TimelineDateMath.minimumBlockMinutes, floored)))
    }

    func resizedInterval(initial: DateInterval, movesStart: Bool, dy: CGFloat) -> DateInterval {
        guard abs(dy) >= 4 else { return initial }
        let minDur = TimeInterval(TimelineDateMath.minimumBlockMinutes * 60)
        if movesStart {
            let moved = TimelineDateMath.snapped(axis.date(at: axis.position(of: initial.start) + dy), within: dayInterval)
            let upper = min(initial.end.addingTimeInterval(-minDur), dayInterval.end.addingTimeInterval(-minDur))
            return DateInterval(start: min(max(moved, dayInterval.start), upper), end: initial.end)
        }
        let moved = TimelineDateMath.snapped(axis.date(at: axis.position(of: initial.end) + dy), within: dayInterval, allowsEnd: true)
        let lower = max(initial.start.addingTimeInterval(minDur), dayInterval.start.addingTimeInterval(minDur))
        return DateInterval(start: initial.start, end: min(max(moved, lower), dayInterval.end))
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
    init(totalWidth: CGFloat, gutterWidth: CGFloat, mode: DayTimelineColumnMode, actualLanes: Int, planLanes: Int = 1) {
        self.gutterWidth = gutterWidth
        self.mode = mode
        let contentW = totalWidth - gutterWidth - 8
        let usable = contentW - 8
        let baseActual = planLanes >= 3 ? 72 : usable * 0.36
        let actualW = min(max(baseActual, CGFloat(actualLanes) * Theme.minimumTarget), usable * 0.5)
        let planW = (usable - actualW).rounded(.down)
        plan = contentW > 0 && mode != .actualOnly ? Span(x: gutterWidth, width: mode == .both ? planW : contentW) : nil
        actual = contentW > 0 && mode != .planOnly ? Span(x: mode == .both ? (gutterWidth + planW + 8) : gutterWidth, width: mode == .both ? (usable - planW) : contentW) : nil
        dividerX = contentW > 0 && mode == .both ? (gutterWidth + planW + 4) : nil
    }

    /// The space between the columns belongs to the nearest one.
    func nearestX(to x: CGFloat) -> CGFloat {
        guard let plan, let actual, let dividerX, plan.x + plan.width ..< actual.x ~= x else { return x }
        return x < dividerX ? plan.x + plan.width - 1 : actual.x + 1
    }
}
