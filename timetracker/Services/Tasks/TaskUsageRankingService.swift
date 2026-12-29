import Foundation

nonisolated struct RankingCandidateTask: Equatable, Sendable {
    let id: UUID
    let updatedAt: Date
}

nonisolated struct RankingStartEvent: Equatable, Sendable {
    let taskID: UUID
    let startedAt: Date
}

nonisolated struct RankingPlannedTask: Equatable, Sendable {
    let taskID: UUID
    let dayKey: String
    let startsAt: Date?
    let minutes: Int?

    static func from(
        lines: [PageLine],
        taskByID: [UUID: TaskNode],
        recurrence: TaskRecurrenceFacts
    ) -> [Self] {
        lines.compactMap { line in
            guard line.kind == .task,
                  let taskID = line.taskID,
                  taskByID[taskID] != nil,
                  line.isCompleted(taskByID: taskByID, recurrence: recurrence) == false
            else {
                return nil
            }
            return Self(
                taskID: recurrence.workTaskID(for: taskID),
                dayKey: line.dayKey,
                startsAt: line.startsAt,
                minutes: line.minutes
            )
        }
    }
}

/// Pure device-local ranking shared by Quick Start, the task picker, widgets,
/// and the Watch snapshot.
nonisolated enum TaskUsageRankingService {
    static let historyWindowDays = 90
    static let defaultFallbackLimit = 4

    static func rank(
        candidates: [RankingCandidateTask],
        starts: [RankingStartEvent],
        planned: [RankingPlannedTask],
        pinnedTaskIDs: [UUID],
        excluding excludedIDs: Set<UUID>,
        now: Date,
        calendar: Calendar,
        limit: Int?,
        fallbackLimit: Int? = defaultFallbackLimit
    ) -> [UUID] {
        if let limit, limit <= 0 { return [] }

        var eligibleByID: [UUID: RankingCandidateTask] = [:]
        eligibleByID.reserveCapacity(candidates.count)
        for candidate in candidates where excludedIDs.contains(candidate.id) == false {
            eligibleByID[candidate.id] = candidate
        }

        var pinned: [UUID] = []
        var pinnedSet = Set<UUID>()
        for id in pinnedTaskIDs where eligibleByID[id] != nil && pinnedSet.insert(id).inserted {
            pinned.append(id)
        }

        let sortedStarts = starts
            .filter { $0.startedAt <= now }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
                return lhs.taskID < rhs.taskID
            }

        let lastTaskID = sortedStarts.last?.taskID
        let nowHour = hourOfDay(for: now, calendar: calendar)
        let nowIsWeekend = calendar.isDateInWeekend(now)

        var scoreByID: [UUID: Double] = [:]
        var lastStartedAtByID: [UUID: Date] = [:]
        var prevTaskID: UUID?

        for start in sortedStarts {
            defer { prevTaskID = start.taskID }
            let days = now.timeIntervalSince(start.startedAt) / 86400
            guard days >= 0, days <= Double(historyWindowDays), eligibleByID[start.taskID] != nil, pinnedSet.contains(start.taskID) == false else { continue }

            let startHour = hourOfDay(for: start.startedAt, calendar: calendar)
            let rawDiff = abs(nowHour - startHour)
            let hourDiff = min(rawDiff, 24.0 - rawDiff)
            let dayKindFactor = calendar.isDateInWeekend(start.startedAt) == nowIsWeekend ? 1.0 : 0.3
            let transitionFactor = (lastTaskID != nil && prevTaskID == lastTaskID) ? 3.0 : 1.0
            let vote = pow(0.5, days / 30.0)
                * exp(-(hourDiff * hourDiff) / 2.0)
                * dayKindFactor
                * transitionFactor
                + pow(0.5, days)

            scoreByID[start.taskID, default: 0] += vote
            if let existing = lastStartedAtByID[start.taskID] {
                if start.startedAt > existing { lastStartedAtByID[start.taskID] = start.startedAt }
            } else {
                lastStartedAtByID[start.taskID] = start.startedAt
            }
        }

        let todayKey = TaskRecurrenceDayKey.value(for: now, timeZone: calendar.timeZone)
        for item in planned where item.dayKey == todayKey {
            guard eligibleByID[item.taskID] != nil, pinnedSet.contains(item.taskID) == false else { continue }
            scoreByID[item.taskID, default: 0] += 1.0
            if let startsAt = item.startsAt,
               let minutes = item.minutes,
               minutes > 0,
               startsAt <= now,
               now < startsAt.addingTimeInterval(TimeInterval(minutes * 60))
            {
                scoreByID[item.taskID, default: 0] += 10.0
            }
        }

        let scored = scoreByID.keys.sorted { lhs, rhs in
            let lhsScore = scoreByID[lhs] ?? 0
            let rhsScore = scoreByID[rhs] ?? 0
            if lhsScore != rhsScore { return lhsScore > rhsScore }
            let lhsStart = lastStartedAtByID[lhs] ?? .distantPast
            let rhsStart = lastStartedAtByID[rhs] ?? .distantPast
            if lhsStart != rhsStart { return lhsStart > rhsStart }
            return lhs < rhs
        }

        let fallbackCandidates = eligibleByID.values
            .filter { pinnedSet.contains($0.id) == false && scoreByID[$0.id] == nil }
            .sorted(byKey: { ($0.updatedAt, $0.id) }, by: DatedIdentityOrder.newestFirst)
            .map(\.id)
        let fallback = fallbackLimit.map { Array(fallbackCandidates.prefix($0)) } ?? fallbackCandidates

        let combined = pinned + scored + fallback
        return limit.map { Array(combined.prefix($0)) } ?? combined
    }

    /// Top 8 suggestions for `now` and each of the next 24 whole hours,
    /// merging adjacent identical lists.
    static func hourlySuggestions(
        candidates: [RankingCandidateTask],
        starts: [RankingStartEvent],
        planned: [RankingPlannedTask],
        pinnedTaskIDs: [UUID],
        excluding excludedIDs: Set<UUID>,
        now: Date,
        calendar: Calendar
    ) -> [SystemSurfaceSuggestionSlot] {
        let hours = 24
        let limit = 8
        let nextHour = calendar.nextDate(
            after: now,
            matching: DateComponents(minute: 0, second: 0),
            matchingPolicy: .nextTime
        ) ?? now.addingTimeInterval(3600)

        var dates = [now]
        dates.reserveCapacity(1 + hours)
        for offset in 0 ..< hours {
            if let hourDate = calendar.date(byAdding: .hour, value: offset, to: nextHour) {
                dates.append(hourDate)
            }
        }

        var slots: [SystemSurfaceSuggestionSlot] = []
        for date in dates {
            let taskIDs = rank(
                candidates: candidates,
                starts: starts,
                planned: planned,
                pinnedTaskIDs: pinnedTaskIDs,
                excluding: excludedIDs,
                now: date,
                calendar: calendar,
                limit: limit
            )
            if slots.last?.taskIDs == taskIDs { continue }
            slots.append(SystemSurfaceSuggestionSlot(from: date, taskIDs: taskIDs))
        }
        return slots
    }

    private static func hourOfDay(for date: Date, calendar: Calendar) -> Double {
        let components = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Double(components.hour ?? 0)
            + Double(components.minute ?? 0) / 60.0
            + Double(components.second ?? 0) / 3600.0
    }
}
