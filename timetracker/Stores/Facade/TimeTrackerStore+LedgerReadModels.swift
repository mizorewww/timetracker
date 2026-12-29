import Foundation

/// The task `goBack` would resume or restore, for UI surfaces.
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

    var previousTimer: PreviousTimer? {
        let taskRevision = taskReadModelRevision
        let ledgerRevision = analyticsRevision
        if let cached = previousTimerCache,
           cached.taskRevision == taskRevision,
           cached.analyticsRevision == ledgerRevision
        {
            return cached.value
        }
        let activeTaskIDs = Set(activeSegments.map(\.taskID))
        var best: LedgerSegmentSnapshot?
        for snapshot in ledgerDomainStore.segmentSnapshotByID.values {
            guard let endedAt = snapshot.endedAt,
                  ledgerDomainStore.isReadable(snapshot),
                  activeTaskIDs.contains(snapshot.taskID) == false,
                  canRecordTime(forTaskID: snapshot.taskID)
            else {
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
        previousTimerCache = (taskRevision, ledgerRevision, value)
        return value
    }

    func allowedBoundaryRange(
        for segmentID: UUID,
        edge: SegmentBoundaryEdge,
        now: Date = Date()
    ) -> ClosedRange<Date>? {
        _ = analyticsRevision
        guard let target = ledgerDomainStore.segmentSnapshotByID[segmentID],
              ledgerDomainStore.isReadable(target)
        else {
            return nil
        }
        let items = ledgerDomainStore.readableSnapshots.map {
            SegmentBoundaryItem(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt)
        }
        return SegmentBoundaryPolicy.allowedRange(
            for: SegmentBoundaryItem(id: target.id, startedAt: target.startedAt, endedAt: target.endedAt),
            edge: edge,
            among: items,
            now: now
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

    func displayPath(for segment: TimeSegment) -> String {
        display(for: segment).path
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
