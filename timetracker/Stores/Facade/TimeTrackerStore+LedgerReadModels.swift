import Foundation

extension TimeTrackerStore {
    func activeSegment(for taskID: UUID) -> TimeSegment? {
        activeSegments.first { $0.taskID == taskID }
    }

    func displayTitle(for segment: TimeSegment) -> String {
        task(for: segment.taskID)?.title
            ?? ledgerDomainStore.session(for: segment.sessionID)?.titleSnapshot
            ?? AppStrings.localized("task.unavailable")
    }

    func displayPath(for segment: TimeSegment) -> String {
        guard taskByID[segment.taskID] != nil else { return AppStrings.localized("task.unavailable.path") }
        return taskParentPathByID[segment.taskID] ?? ""
    }

    func segmentEditorDraft(for segment: TimeSegment) -> SegmentEditorDraft? {
        guard let session = ledgerDomainStore.session(for: segment.sessionID) else { return nil }
        let linkedRuns = pomodoroRuns.filter { run in
            run.sessionID == segment.sessionID &&
                run.deletedAt == nil &&
                run.endedAt == nil
        }
        guard linkedRuns.count <= 1,
              linkedRuns.allSatisfy({
                  $0.state == .focusing || $0.state == .interrupted
              })
        else {
            return nil
        }
        let run = linkedRuns.first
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
