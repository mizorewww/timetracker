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
}

/// In-memory state right after a timer is stopped locally on this device.
struct RecentlyStoppedTimer: Equatable, Sendable {
    let segmentID: UUID
    let taskID: UUID
    let title: String
    let iconName: String
    let colorHex: String
    let stoppedAt: Date
    let initialNote: String
}

/// In-memory record of classifying an unassigned running timer from `TimerBarView`.
struct RecentlyClassifiedSegment: Equatable, Sendable {
    let segmentID: UUID
    let classifiedAt: Date
}

extension TimeTrackerStore {
    func activeSegment(for taskID: UUID) -> TimeSegment? {
        activeSegments.first { $0.taskID == taskID }
    }

    /// Latest readable ended segment at or before now whose task is trackable
    /// and not currently running. Must stay aligned with
    /// `SwiftDataTimeTrackingRepository.previousTrackableEndedSegment(before:excludingTaskIDs:trackableTaskIDs:)`.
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
        let activeTaskIDs = Set(activeSegments.map(\.taskID))
        var best: LedgerSegmentSnapshot?
        var nextBoundary: Date?
        for snapshot in ledgerDomainStore.segmentSnapshotByID.values {
            guard let endedAt = snapshot.endedAt,
                  ledgerDomainStore.isReadable(snapshot),
                  activeTaskIDs.contains(snapshot.taskID) == false,
                  canRecordTime(forTaskID: snapshot.taskID)
            else {
                continue
            }
            guard endedAt <= now else {
                nextBoundary = nextBoundary.map { min($0, endedAt) } ?? endedAt
                continue
            }
            if let current = best, let currentEnd = current.endedAt {
                if endedAt < currentEnd { continue }
                if endedAt == currentEnd,
                   DatedIdentityOrder.newestFirst((snapshot.startedAt, snapshot.id), (current.startedAt, current.id)) == false
                {
                    continue
                }
            }
            best = snapshot
        }
        let value = best.map { snapshot in
            let session = ledgerDomainStore.session(for: snapshot.sessionID)
            let display = taskDisplay(
                for: snapshot.taskID,
                titleSnapshot: session?.titleSnapshot
            )
            let visual = display.visual
            return PreviousTimer(
                segmentID: snapshot.id,
                taskID: snapshot.taskID,
                title: display.title,
                iconName: visual.symbolName,
                colorHex: visual.colorHex,
                endedAt: snapshot.endedAt ?? snapshot.startedAt,
                note: UserText.note(session?.note)
            )
        }
        previousTimerCache = (taskRevision, ledgerRevision, nextBoundary, value)
        return value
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
