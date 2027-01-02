import Foundation

/// The most recently ended eligible timer, for UI surfaces.
struct PreviousTimer: Equatable, Sendable {
    let segmentID: UUID
    let taskID: UUID
    let title: String
    let iconName: String
    let colorHex: String
    let endedAt: Date
    let note: String?
    /// It was a focus that came to its end, and was not stopped.
    let isFinishedFocus: Bool
}

/// The timer stopped last. What it was is read from its record,
/// which may be changed meanwhile.
struct RecentlyStoppedTimer: Equatable, Sendable {
    let segmentID: UUID
    let stoppedAt: Date

    /// Whether it is too long ago to ask for a note.
    var isOver: Bool {
        stoppedAt.timeIntervalSinceNow < -5 * 60
    }
}

extension TimeTrackerStore {
    /// Also that of another day of a repeating task.
    func activeSegment(for taskID: UUID) -> TimeSegment? {
        let runningID = taskDomainStore.recurrence.runningTaskID(for: taskID, among: activeSegments.map(\.taskID))
        return runningID.flatMap { id in activeSegments.first { $0.taskID == id } }
    }

    /// `message` that a task was completed. That does not stop its timer, so it says when one still runs.
    func completedMessage(_ message: String, taskID: UUID?) -> String {
        guard let taskID, activeSegment(for: taskID) != nil else { return message }
        return String(format: AppStrings.localized("tasks.undo.stillTimedFormat"), message)
    }

    /// The timer that ended last and `canResume`.
    var previousTimer: PreviousTimer? {
        let now = Date()
        let taskRevision = taskReadModelRevision
        let ledgerRevision = analyticsRevision
        if let cached = previousTimerCache,
           cached.taskRevision == taskRevision,
           cached.analyticsRevision == ledgerRevision,
           cached.validUntil.map({ now < $0 }) ?? true
        {
            return cached.value
        }
        var best: LedgerSegmentSnapshot?
        var nextBoundary: Date?
        for snapshot in ledgerDomainStore.segmentSnapshotByID.values {
            guard let endedAt = snapshot.endedAt,
                  ledgerDomainStore.isReadable(snapshot),
                  canResume(snapshot.taskID)
            else {
                continue
            }
            guard endedAt <= now else {
                nextBoundary = nextBoundary.map { min($0, endedAt) } ?? endedAt
                continue
            }
            if let best, let bestEnd = best.endedAt, SwiftDataTimeTrackingRepository.endedLater(
                (bestEnd, (best.startedAt, best.id)), (endedAt, (snapshot.startedAt, snapshot.id))
            ) { continue }
            best = snapshot
        }
        let value = best.map(previousTimer)
        previousTimerCache = (taskRevision, ledgerRevision, nextBoundary, value)
        return value
    }

    /// From the end of the last record of the day until `now`, or until the timers that run began.
    func latestUntrackedTime(at now: Date) -> DateInterval? {
        let end = activeSegments.map(\.startedAt).min() ?? now
        guard let day = Calendar.current.dateInterval(of: .day, for: now),
              let start = visibleSegments(overlapping: day, now: now).compactMap(\.endedAt).filter({ $0 <= end }).max(),
              end.timeIntervalSince(start) >= 60
        else { return nil }
        return DateInterval(start: start, end: end)
    }

    func canResume(_ taskID: UUID) -> Bool {
        SwiftDataTimeTrackingRepository.canResume(
            taskID, running: Set(activeSegments.map(\.taskID)), trackable: trackableTaskIDs, recurrence: taskDomainStore.recurrence
        )
    }

    /// The record of `recentlyStoppedTimer` as it is now, while it `canResume`. That of an earlier day still
    /// takes its note, whatever became of today.
    var stoppedTimerRecord: PreviousTimer? {
        recentlyStoppedTimer
            .flatMap { ledgerDomainStore.segment(for: $0.segmentID) }
            .flatMap { canResume($0.taskID) || latestTaskID(for: $0.taskID) != $0.taskID ? $0 : nil }
            .map { previousTimer(from: LedgerSegmentSnapshot($0)) }
    }

    private func previousTimer(from segment: LedgerSegmentSnapshot) -> PreviousTimer {
        let session = ledgerDomainStore.session(for: segment.sessionID)
        let display = taskDisplay(for: segment.taskID, titleSnapshot: session?.titleSnapshot)
        return PreviousTimer(
            segmentID: segment.id,
            taskID: segment.taskID,
            title: display.title,
            iconName: display.visual.symbolName,
            colorHex: display.visual.colorHex,
            endedAt: segment.endedAt ?? segment.startedAt,
            note: UserText.note(session?.note),
            isFinishedFocus: pomodoroRuns.contains { $0.taskID == segment.taskID && $0.lastFocusFinishedAt == segment.endedAt }
        )
    }

    func taskDisplay(for taskID: UUID, titleSnapshot: String? = nil) -> TrackedTaskDisplay {
        TrackedTaskDisplay.resolve(
            taskID: taskID,
            task: task(for: taskID),
            parentPath: taskParentPathByID[taskID],
            titleSnapshot: titleSnapshot
        )
    }

    func display(for segment: TimeSegment) -> TrackedTaskDisplay {
        taskDisplay(
            for: segment.taskID,
            titleSnapshot: ledgerDomainStore.session(for: segment.sessionID)?.titleSnapshot
        )
    }

    func displayTitle(for segment: TimeSegment) -> String {
        display(for: segment).title
    }

    func segmentEditorDraft(for segment: TimeSegment) -> SegmentEditorDraft? {
        guard let session = ledgerDomainStore.session(for: segment.sessionID) else { return nil }
        let run = pomodoroRuns.first { $0.sessionID == segment.sessionID && $0.isOpen }
        return SegmentEditorDraft(
            segment: segment,
            note: session.note ?? "",
            sessionMutationID: session.clientMutationID,
            pomodoroPhase: run.map(PomodoroPhaseToken.init)
        )
    }

    func segmentEditorDraft(for segmentID: UUID) -> SegmentEditorDraft? {
        guard let segment = ledgerDomainStore.segment(for: segmentID),
              segment.deletedAt == nil,
              isReadableLedgerSegment(segment)
        else {
            return nil
        }
        return segmentEditorDraft(for: segment)
    }

    func visibleSegments(
        overlapping interval: DateInterval,
        taskIDs: Set<UUID>? = nil,
        now: Date
    ) -> [TimeSegment] {
        ledgerDomainStore.segments(overlapping: interval, taskIDs: taskIDs, now: now)
    }

    func visibleSessions(for segments: [TimeSegment]) -> [TimeSession] {
        ledgerDomainStore.sessions(for: Set(segments.map(\.sessionID)))
    }

    func visibleRecentSegments(
        forTaskIDs taskIDs: Set<UUID>,
        limit: Int = LedgerStore.maximumRecentSegmentsPerTask
    ) -> [TimeSegment] {
        ledgerDomainStore.segments(forTaskIDs: taskIDs)
            .sorted(byKey: \.startOrderKey, by: DatedIdentityOrder.newestFirst)
            .prefix(limit)
            .map(\.self)
    }
}
