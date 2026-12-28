import Foundation

typealias WatchActiveTimerSnapshot = SystemSurfaceTimerSnapshot
typealias WatchRecentTaskSnapshot = SystemSurfaceRecentTaskSnapshot

nonisolated struct WatchEndedSegmentSnapshot: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var taskID: UUID
    var title: String
    var path: String
    var startedAt: Date
    var endedAt: Date
    var colorHex: String?
    var iconName: String?
    var note: String?
    var isManual: Bool = false
    var canContinue: Bool = true
    var isTrackable: Bool = true
}

nonisolated struct WatchStateSnapshot: Codable, Equatable, Sendable {
    var generatedAt: Date
    var activeTimers: [WatchActiveTimerSnapshot]
    var recentEndedSegments: [WatchEndedSegmentSnapshot] = []
    var suggestions: [SystemSurfaceSuggestionSlot] = []
    var recentTasks: [WatchRecentTaskSnapshot]
    var processedCommandIDs: [UUID] = []

    nonisolated static var empty: WatchStateSnapshot {
        WatchStateSnapshot(
            generatedAt: Date(),
            activeTimers: [],
            recentEndedSegments: [],
            suggestions: [],
            recentTasks: [],
            processedCommandIDs: []
        )
    }

    func isAtLeastAsRecent(as other: WatchStateSnapshot) -> Bool {
        generatedAt >= other.generatedAt
    }

    /// A snapshot stamped further ahead than the clock-skew allowance would
    /// otherwise shadow every newer one.
    func isPlausible(at now: Date) -> Bool {
        generatedAt.timeIntervalSince(now) <= SystemSurfaceLimits.maximumFutureClockSkew
    }

    /// Newest-started running timer, matching `segmentsRunning(at:)`.
    var latestActiveTimer: WatchActiveTimerSnapshot? {
        activeTimers.min { lhs, rhs in
            lhs.startedAt != rhs.startedAt ? lhs.startedAt > rhs.startedAt : lhs.id < rhs.id
        }
    }

    /// Most recently ended segment.
    var latestEndedSegment: WatchEndedSegmentSnapshot? {
        recentEndedSegments.min(by: Self.newestEndedFirst)
    }

    /// Latest trackable ended segment whose task is not currently running.
    var goBackResumeCandidate: WatchEndedSegmentSnapshot? {
        let runningTaskIDs = Set(activeTimers.map(\.taskID))
        return recentEndedSegments
            .sorted(by: Self.newestEndedFirst)
            .first { $0.isTrackable && runningTaskIDs.contains($0.taskID) == false }
    }

    /// Picks the last suggestion slot with `from <= max(now, generatedAt)` so
    /// minor iPhone-ahead clock skew still surfaces the initial slot.
    func suggestionTaskIDs(
        at now: Date,
        excluding excludedTaskIDs: Set<UUID> = [],
        limit: Int = 6
    ) -> [UUID] {
        let reference = max(now, generatedAt)
        guard let slot = suggestions
            .filter({ $0.from <= reference })
            .max(by: { $0.from < $1.from })
        else {
            return []
        }
        let knownTaskIDs = Set(recentTasks.map(\.taskID))
        var seen = excludedTaskIDs
        var result: [UUID] = []
        for taskID in slot.taskIDs where knownTaskIDs.contains(taskID) && seen.insert(taskID).inserted {
            result.append(taskID)
            if result.count == limit { break }
        }
        return result
    }

    var boundaryItems: [SegmentBoundaryItem] {
        activeTimers.map { SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: nil) }
            + recentEndedSegments.map { SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt) }
    }

    func segmentTitle(for segmentID: UUID) -> String? {
        if let active = activeTimers.first(where: { $0.id == segmentID }) {
            return active.title
        }
        return recentEndedSegments.first(where: { $0.id == segmentID })?.title
    }

    /// Pure projection: applies pending Watch commands in order on top of the
    /// latest iPhone snapshot so the Watch updates immediately even offline.
    func applying(
        _ commands: [WatchTimerCommand],
        now: Date,
        unassignedTitle: String
    ) -> WatchStateSnapshot {
        guard commands.isEmpty == false else { return self }

        var processed = Set(processedCommandIDs)
        var active = activeTimers
        var ended = recentEndedSegments
        var knownSegmentIDs = Set(active.map(\.id)).union(ended.map(\.id))
        var noteByActiveID: [UUID: String] = [:]

        func resolveDisplay(
            for taskID: UUID?
        ) -> (taskID: UUID, title: String, path: String, colorHex: String?, iconName: String?) {
            guard let taskID, taskID != UnassignedTask.id else {
                return (
                    UnassignedTask.id,
                    unassignedTitle,
                    "",
                    UnassignedTask.colorHex,
                    UnassignedTask.iconName
                )
            }
            if let task = recentTasks.first(where: { $0.taskID == taskID }) {
                return (task.taskID, task.title, task.path, task.colorHex, task.iconName)
            }
            if let seg = ended.first(where: { $0.taskID == taskID && $0.isTrackable }) {
                return (seg.taskID, seg.title, seg.path, seg.colorHex, seg.iconName)
            }
            if let seg = active.first(where: { $0.taskID == taskID }) {
                return (seg.taskID, seg.title, seg.path, seg.colorHex, seg.iconName)
            }
            return (
                UnassignedTask.id,
                unassignedTitle,
                "",
                UnassignedTask.colorHex,
                UnassignedTask.iconName
            )
        }

        func stopActive(_ segment: WatchActiveTimerSnapshot, at stopTime: Date) {
            active.removeAll { $0.id == segment.id }
            ended.append(
                WatchEndedSegmentSnapshot(
                    id: segment.id,
                    taskID: segment.taskID,
                    title: segment.title,
                    path: segment.path,
                    startedAt: segment.startedAt,
                    endedAt: max(stopTime, segment.startedAt),
                    colorHex: segment.colorHex,
                    iconName: segment.iconName,
                    note: noteByActiveID.removeValue(forKey: segment.id),
                    isManual: false,
                    canContinue: segment.endsAt == nil,
                    isTrackable: true
                )
            )
        }

        func earliestStart(after date: Date) -> Date? {
            guard now > date else { return nil }
            let starts = active.map(\.startedAt) + ended.map(\.startedAt)
            return starts.filter { $0 > date && $0 <= now }.min()
        }

        func applyStart(requestedTaskID: UUID?, alongside: Bool, segmentID: UUID, at t: Date) {
            guard knownSegmentIDs.contains(segmentID) == false else { return }
            let display = resolveDisplay(for: requestedTaskID)

            let running = active
                .sorted(by: Self.oldestActiveFirst)
                .first { $0.taskID == display.taskID && $0.startedAt <= t }

            let toStop = active.filter {
                $0.id != running?.id
                    && $0.startedAt < t
                    && ($0.taskID == display.taskID || alongside == false)
            }
            for segment in toStop {
                stopActive(segment, at: t)
            }

            if running != nil {
                return
            }

            let nextStart = earliestStart(after: t)
            let windowStart = t.addingTimeInterval(-TimerGoBackPolicy.undoWindow)
            let activeInWindow = active.filter { $0.startedAt < t }
            let endedInWindow = ended.filter { $0.startedAt < t && $0.endedAt > windowStart }

            if activeInWindow.isEmpty,
               let previous = endedInWindow
                   .filter({ $0.taskID == display.taskID })
                   .max(by: { $0.endedAt < $1.endedAt }),
               endedInWindow.allSatisfy({ $0.endedAt <= previous.endedAt }),
               t.timeIntervalSince(previous.endedAt) < TimerGoBackPolicy.undoWindow,
               previous.canContinue
            {
                ended.removeAll { $0.id == previous.id }
                knownSegmentIDs.insert(segmentID)
                if let nextStart {
                    ended.append(
                        WatchEndedSegmentSnapshot(
                            id: segmentID,
                            taskID: previous.taskID,
                            title: previous.title,
                            path: previous.path,
                            startedAt: previous.startedAt,
                            endedAt: nextStart,
                            colorHex: previous.colorHex,
                            iconName: previous.iconName,
                            note: previous.note,
                            isManual: false,
                            canContinue: true,
                            isTrackable: true
                        )
                    )
                } else {
                    if let note = previous.note {
                        noteByActiveID[segmentID] = note
                    }
                    active.append(
                        WatchActiveTimerSnapshot(
                            id: segmentID,
                            taskID: previous.taskID,
                            title: previous.title,
                            path: previous.path,
                            startedAt: previous.startedAt,
                            endsAt: nil,
                            colorHex: previous.colorHex,
                            iconName: previous.iconName
                        )
                    )
                }
                return
            }

            knownSegmentIDs.insert(segmentID)
            if let nextStart {
                ended.append(
                    WatchEndedSegmentSnapshot(
                        id: segmentID,
                        taskID: display.taskID,
                        title: display.title,
                        path: display.path,
                        startedAt: t,
                        endedAt: nextStart,
                        colorHex: display.colorHex,
                        iconName: display.iconName,
                        note: nil,
                        isManual: false,
                        canContinue: true,
                        isTrackable: true
                    )
                )
            } else {
                active.append(
                    WatchActiveTimerSnapshot(
                        id: segmentID,
                        taskID: display.taskID,
                        title: display.title,
                        path: display.path,
                        startedAt: t,
                        endsAt: nil,
                        colorHex: display.colorHex,
                        iconName: display.iconName
                    )
                )
            }
        }

        for command in commands {
            guard processed.insert(command.id).inserted else { continue }
            let t = min(command.issuedAt, now)

            switch command.action {
            case let .start(taskID, alongside):
                applyStart(requestedTaskID: taskID, alongside: alongside, segmentID: command.id, at: t)

            case let .stop(segmentID):
                if let running = active.first(where: { $0.id == segmentID }) {
                    stopActive(running, at: t)
                } else if let idx = ended.firstIndex(where: { $0.id == segmentID }) {
                    let seg = ended[idx]
                    let closedBySwitch = active.contains { $0.id != seg.id && $0.startedAt == seg.endedAt }
                        || ended.contains { $0.id != seg.id && $0.startedAt == seg.endedAt }
                    if seg.endedAt > t, t > seg.startedAt, closedBySwitch {
                        ended[idx].endedAt = t
                    }
                }

            case .goBack:
                guard knownSegmentIDs.contains(command.id) == false else { continue }
                let runningItems: [(id: UUID, taskID: UUID, startedAt: Date, endedAt: Date?)] = (
                    active.filter { $0.startedAt <= t }.map { ($0.id, $0.taskID, $0.startedAt, nil) }
                        + ended.filter { $0.startedAt <= t && $0.endedAt > t }.map { ($0.id, $0.taskID, $0.startedAt, $0.endedAt) }
                ).sorted { lhs, rhs in
                    lhs.startedAt != rhs.startedAt ? lhs.startedAt > rhs.startedAt : lhs.id < rhs.id
                }
                let current = runningItems.first

                if let current,
                   TimerGoBackPolicy.mode(latestActiveStartedAt: current.startedAt, now: t) == .undo
                {
                    let switchTime = current.startedAt
                    let inheritedEnd = current.endedAt
                    let endedAtSwitch = ended
                        .filter { $0.id != current.id && $0.endedAt == switchTime }
                        .sorted { lhs, rhs in
                            lhs.startedAt != rhs.startedAt ? lhs.startedAt < rhs.startedAt : lhs.id < rhs.id
                        }

                    active.removeAll { $0.id == current.id }
                    ended.removeAll { $0.id == current.id }
                    noteByActiveID.removeValue(forKey: current.id)

                    var runningTaskIDs = Set(runningItems.filter { $0.id != current.id }.map(\.taskID))
                    var pendingSegmentID: UUID? = command.id

                    for previous in endedAtSwitch {
                        guard previous.isManual == false,
                              runningTaskIDs.contains(previous.taskID) == false,
                              previous.isTrackable
                        else {
                            continue
                        }
                        let newID = pendingSegmentID ?? UUID()
                        pendingSegmentID = nil
                        knownSegmentIDs.insert(newID)
                        runningTaskIDs.insert(previous.taskID)

                        let resumedStart: Date
                        let resumedNote: String?
                        if previous.canContinue {
                            ended.removeAll { $0.id == previous.id }
                            resumedStart = previous.startedAt
                            resumedNote = previous.note
                        } else {
                            resumedStart = t
                            resumedNote = nil
                        }

                        if let inheritedEnd {
                            ended.append(
                                WatchEndedSegmentSnapshot(
                                    id: newID,
                                    taskID: previous.taskID,
                                    title: previous.title,
                                    path: previous.path,
                                    startedAt: resumedStart,
                                    endedAt: inheritedEnd,
                                    colorHex: previous.colorHex,
                                    iconName: previous.iconName,
                                    note: resumedNote,
                                    isManual: false,
                                    canContinue: true,
                                    isTrackable: true
                                )
                            )
                        } else {
                            if let resumedNote {
                                noteByActiveID[newID] = resumedNote
                            }
                            active.append(
                                WatchActiveTimerSnapshot(
                                    id: newID,
                                    taskID: previous.taskID,
                                    title: previous.title,
                                    path: previous.path,
                                    startedAt: resumedStart,
                                    endsAt: nil,
                                    colorHex: previous.colorHex,
                                    iconName: previous.iconName
                                )
                            )
                        }
                    }
                } else {
                    let runningTaskIDs = Set(runningItems.map(\.taskID))
                    if let candidate = ended
                        .sorted(by: Self.newestEndedFirst)
                        .first(where: { $0.endedAt <= t && $0.isTrackable && runningTaskIDs.contains($0.taskID) == false })
                    {
                        applyStart(
                            requestedTaskID: candidate.taskID,
                            alongside: false,
                            segmentID: command.id,
                            at: t
                        )
                    }
                }

            case let .moveBoundary(segmentID, edge, date):
                let items = active.map { SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: nil) }
                    + ended.map { SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt) }
                guard let target = items.first(where: { $0.id == segmentID }),
                      let range = SegmentBoundaryPolicy.allowedRange(for: target, edge: edge, among: items, now: t),
                      range.contains(date)
                else {
                    continue
                }
                let adjacentIDs = Set(SegmentBoundaryPolicy.adjacentIDs(for: target, edge: edge, among: items))
                let oppositeEdge: SegmentBoundaryEdge = edge == .start ? .end : .start

                func applyEdge(_ edgeToMove: SegmentBoundaryEdge, id: UUID) {
                    if let idx = active.firstIndex(where: { $0.id == id }) {
                        if edgeToMove == .start {
                            active[idx].startedAt = date
                        }
                    } else if let idx = ended.firstIndex(where: { $0.id == id }) {
                        switch edgeToMove {
                        case .start: ended[idx].startedAt = date
                        case .end: ended[idx].endedAt = date
                        }
                    }
                }

                applyEdge(edge, id: segmentID)
                for adjacentID in adjacentIDs {
                    applyEdge(oppositeEdge, id: adjacentID)
                }

            case let .setNote(segmentID, text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalized = trimmed.isEmpty ? nil : trimmed
                if let idx = ended.firstIndex(where: { $0.id == segmentID }) {
                    ended[idx].note = normalized
                } else if active.contains(where: { $0.id == segmentID }) {
                    noteByActiveID[segmentID] = normalized
                }

            case .addInboxItem:
                break
            }
        }

        return WatchStateSnapshot(
            generatedAt: generatedAt,
            activeTimers: active.sorted(by: Self.oldestActiveFirst),
            recentEndedSegments: ended.sorted(by: Self.newestEndedFirst),
            suggestions: suggestions,
            recentTasks: recentTasks,
            processedCommandIDs: processedCommandIDs
        )
    }

    private static func oldestActiveFirst(_ lhs: WatchActiveTimerSnapshot, _ rhs: WatchActiveTimerSnapshot) -> Bool {
        lhs.startedAt != rhs.startedAt ? lhs.startedAt < rhs.startedAt : lhs.id < rhs.id
    }

    private static func newestEndedFirst(_ lhs: WatchEndedSegmentSnapshot, _ rhs: WatchEndedSegmentSnapshot) -> Bool {
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt > rhs.endedAt }
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
        return lhs.id < rhs.id
    }
}
