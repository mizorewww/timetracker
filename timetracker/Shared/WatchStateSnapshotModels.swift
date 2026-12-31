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

    /// Most recently ended segment.
    var latestEndedSegment: WatchEndedSegmentSnapshot? {
        recentEndedSegments.min(by: Self.newestEndedFirst)
    }

    /// Latest trackable ended segment whose task is not currently running.
    var previousResumeCandidate: WatchEndedSegmentSnapshot? {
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

    /// Whether starting `timer` is still the latest undoable change at `now`.
    func canUndoStart(of timer: WatchActiveTimerSnapshot, now: Date) -> Bool {
        Self.canUndoStart(
            of: timer,
            activeTimers: activeTimers,
            recentEndedSegments: recentEndedSegments,
            now: now
        )
    }

    private static func canUndoStart(
        of timer: WatchActiveTimerSnapshot,
        activeTimers: [WatchActiveTimerSnapshot],
        recentEndedSegments: [WatchEndedSegmentSnapshot],
        now: Date
    ) -> Bool {
        // A focus can be stopped, but its start is not taken back.
        guard timer.endsAt == nil, TimerGoBackPolicy.canUndo(startedAt: timer.startedAt, now: now) else {
            return false
        }
        let hasLaterStop = recentEndedSegments.contains {
            $0.isManual == false && $0.endedAt > timer.startedAt && $0.endedAt <= now
        }
        guard hasLaterStop == false else { return false }
        return activeTimers.contains { $0.id != timer.id && $0.startedAt > timer.startedAt } == false
    }

    /// Shows the commands the iPhone has not handled yet, also those given
    /// before this snapshot was made. The iPhone settles the rare cases.
    func applying(
        _ commands: [WatchTimerCommand],
        now: Date,
        unassignedTitle: String
    ) -> WatchStateSnapshot {
        guard commands.isEmpty == false else { return self }
        var processed = Set(processedCommandIDs)
        var active = activeTimers
        var ended = recentEndedSegments
        var knownIDs = Set(active.map(\.id)).union(ended.map(\.id))
        var noteByActiveID: [UUID: String] = [:]

        func taskInfo(for taskID: UUID?) -> (UUID, String, String, String?, String?) {
            if let taskID, taskID != UnassignedTask.id {
                if let t = recentTasks.first(where: { $0.taskID == taskID }) {
                    return (t.taskID, t.title, t.path, t.colorHex, t.iconName)
                }
                if let s = ended.first(where: { $0.taskID == taskID && $0.isTrackable }) {
                    return (s.taskID, s.title, s.path, s.colorHex, s.iconName)
                }
                if let s = active.first(where: { $0.taskID == taskID }) {
                    return (s.taskID, s.title, s.path, s.colorHex, s.iconName)
                }
            }
            return (UnassignedTask.id, unassignedTitle, "", UnassignedTask.colorHex, UnassignedTask.iconName)
        }

        func stopActive(_ seg: WatchActiveTimerSnapshot, at stopTime: Date) {
            active.removeAll { $0.id == seg.id }
            ended.append(WatchEndedSegmentSnapshot(
                id: seg.id, taskID: seg.taskID, title: seg.title, path: seg.path,
                startedAt: seg.startedAt, endedAt: max(stopTime, seg.startedAt),
                colorHex: seg.colorHex, iconName: seg.iconName,
                note: noteByActiveID.removeValue(forKey: seg.id),
                isManual: false, canContinue: seg.endsAt == nil, isTrackable: true
            ))
        }

        for command in commands where processed.insert(command.id).inserted {
            let t = min(command.issuedAt, now)
            switch command.action {
            case let .start(taskID, alongside):
                guard knownIDs.contains(command.id) == false else { continue }
                let (tid, title, path, colorHex, iconName) = taskInfo(for: taskID)
                let kept = active.first { $0.taskID == tid }
                for seg in active where seg.id != kept?.id && (seg.taskID == tid || alongside == false) {
                    stopActive(seg, at: t)
                }
                guard kept == nil else { continue }
                knownIDs.insert(command.id)
                active.append(WatchActiveTimerSnapshot(
                    id: command.id, taskID: tid, title: title, path: path,
                    startedAt: t, endsAt: nil, colorHex: colorHex, iconName: iconName
                ))

            case let .stop(segmentID, taskID):
                if let seg = active.first(where: { $0.id == segmentID }) ?? active.first(where: { $0.taskID == taskID }) {
                    stopActive(seg, at: t)
                }

            case let .undoStart(segmentID):
                guard knownIDs.contains(command.id) == false,
                      let current = active.first(where: { $0.id == segmentID }),
                      Self.canUndoStart(of: current, activeTimers: active, recentEndedSegments: ended, now: t)
                else { continue }
                let switchTime = current.startedAt
                active.removeAll { $0.id == current.id }
                noteByActiveID.removeValue(forKey: current.id)
                var runningTaskIDs = Set(active.map(\.taskID))
                var nextID: UUID? = command.id
                for prev in ended where prev.endedAt == switchTime && prev.isManual == false {
                    guard runningTaskIDs.insert(prev.taskID).inserted else { continue }
                    // One that cannot continue in a new record goes on as the record it is.
                    let id = prev.canContinue ? nextID ?? UUID() : prev.id
                    nextID = nil
                    knownIDs.insert(id)
                    ended.removeAll { $0.id == prev.id }
                    if let note = prev.note { noteByActiveID[id] = note }
                    active.append(WatchActiveTimerSnapshot(
                        id: id, taskID: prev.taskID, title: prev.title, path: prev.path,
                        startedAt: prev.startedAt, endsAt: nil,
                        colorHex: prev.colorHex, iconName: prev.iconName
                    ))
                }

            case let .moveBoundary(segmentID, taskID, edge, date):
                let items = active.map { SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: nil) }
                    + ended.map { SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt) }
                let target = items.first { $0.id == segmentID }
                    ?? active.first { $0.taskID == taskID }.flatMap { seg in items.first { $0.id == seg.id } }
                guard let target,
                      let range = SegmentBoundaryPolicy.allowedRange(for: target, edge: edge, among: items, now: t),
                      range.contains(date)
                else { continue }
                let opposite: SegmentBoundaryEdge = edge == .start ? .end : .start
                let edits = [(target.id, edge)]
                    + SegmentBoundaryPolicy.adjacentIDs(for: target, edge: edge, among: items).map { ($0, opposite) }
                for (id, e) in edits {
                    if let idx = active.firstIndex(where: { $0.id == id }), e == .start {
                        active[idx].startedAt = date
                    } else if let idx = ended.firstIndex(where: { $0.id == id }) {
                        if e == .start { ended[idx].startedAt = date } else { ended[idx].endedAt = date }
                    }
                }

            case let .setNote(segmentID, taskID, text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalized = trimmed.isEmpty ? nil : trimmed
                if let idx = ended.firstIndex(where: { $0.id == segmentID }) {
                    ended[idx].note = normalized
                } else if let seg = active.first(where: { $0.id == segmentID })
                    ?? active.first(where: { $0.taskID == taskID })
                {
                    noteByActiveID[seg.id] = normalized
                }

            case .addInboxItem:
                break
            }
        }

        return WatchStateSnapshot(
            generatedAt: generatedAt,
            activeTimers: active.currentFirst(),
            recentEndedSegments: ended.sorted(by: Self.newestEndedFirst),
            suggestions: suggestions,
            recentTasks: recentTasks,
            processedCommandIDs: processedCommandIDs
        )
    }

    private static func newestEndedFirst(_ lhs: WatchEndedSegmentSnapshot, _ rhs: WatchEndedSegmentSnapshot) -> Bool {
        if lhs.endedAt != rhs.endedAt { return lhs.endedAt > rhs.endedAt }
        if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
        return lhs.id < rhs.id
    }
}
