import Foundation
import SwiftData
import Testing
@testable import timetracker

/// Whatever arrives in whatever order, the open store shows the records that
/// one opened afterwards would show.
@Suite(.serialized)
@MainActor
struct LedgerVisibilityTests {
    @Test
    func anOpenStoreShowsWhatAFreshOneWould() throws {
        let context = try makeTestContext()
        let repository = SwiftDataTaskRepository(context: context, deviceID: "seed")
        let work = try repository.createTask(title: "Work", parentID: nil)
        let study = try repository.createTask(title: "Study", parentID: nil)
        let sibling = ModelContext(context.container)
        let now = Date()
        for offset in 1 ... 5 {
            let start = now.addingTimeInterval(Double(-offset) * 86400)
            insertSegment(
                taskID: offset.isMultiple(of: 2) ? work.id : study.id,
                startedAt: start,
                endedAt: start.addingTimeInterval(300),
                into: sibling
            )
        }
        try sibling.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        try expectMatchesFreshStore(store, container: context.container)

        _ = try store.startTask(#require(store.task(for: work.id)))
        try expectMatchesFreshStore(store, container: context.container)

        try store.stopTimer(taskID: work.id)
        try expectMatchesFreshStore(store, container: context.container)

        // An old record moves to another day.
        let old = try #require(store.ledgerDomainStore.readableSnapshots.min { $0.startedAt < $1.startedAt })
        var draft = try #require(store.segmentEditorDraft(for: old.id))
        draft.startedAt = old.startedAt.addingTimeInterval(-3 * 86400)
        draft.endedAt = draft.startedAt.addingTimeInterval(900)
        try store.commitSegmentDraft(draft)
        try expectMatchesFreshStore(store, container: context.container)

        // Another device stops a timer of yesterday at a time yesterday.
        let forgotten = insertSegment(
            taskID: study.id, startedAt: now.addingTimeInterval(-30 * 3600), endedAt: nil, into: sibling
        )
        try sibling.save()
        store.refreshStoreScopedTimerReadModels()
        #expect(store.activeSegments.map(\.id) == [forgotten.id])
        forgotten.endedAt = now.addingTimeInterval(-26 * 3600)
        forgotten.updatedAt = Date()
        try sibling.save()
        store.refreshStoreScopedTimerReadModels()
        try expectMatchesFreshStore(store, container: context.container)

        // A staged import delivers a segment and session before their task.
        // Of today, also just after midnight: this refresh reads no other day.
        let lateTaskID = UUID()
        insertSegment(
            taskID: lateTaskID, startedAt: Calendar.current.startOfDay(for: now), endedAt: now, into: sibling
        )
        try sibling.save()
        store.refreshStoreScopedTimerReadModels()
        try expectMatchesFreshStore(store, container: context.container)

        let lateTask = TaskNode(title: "Late", parentID: nil, deviceID: "remote")
        lateTask.id = lateTaskID
        sibling.insert(lateTask)
        try sibling.save()
        store.refreshStoreScopedTimerReadModels(includingTasks: true)
        try expectMatchesFreshStore(store, container: context.container)
        #expect(store.ledgerDomainStore.readableSnapshots.contains { $0.taskID == lateTaskID })

        let deleted = try #require(store.ledgerDomainStore.readableSnapshots(forTaskID: lateTaskID).first)
        try store.deleteSegment(deleted.id, expectedBaseline: nil)
        try expectMatchesFreshStore(store, container: context.container)
    }

    @discardableResult
    private func insertSegment(
        taskID: UUID, startedAt: Date, endedAt: Date?, into context: ModelContext
    ) -> TimeSegment {
        let session = TimeSession(taskID: taskID, source: .timer, deviceID: "remote", startedAt: startedAt)
        context.insert(session)
        let segment = TimeSegment(
            sessionID: session.id,
            taskID: taskID,
            source: .timer,
            deviceID: "remote",
            startedAt: startedAt,
            endedAt: endedAt
        )
        context.insert(segment)
        return segment
    }

    private func expectMatchesFreshStore(
        _ store: TimeTrackerStore,
        container: ModelContainer
    ) throws {
        let fresh = TimeTrackerStore()
        try fresh.configureIfNeeded(context: ModelContext(container))
        #expect(byID(store.ledgerDomainStore.readableSnapshots) == byID(fresh.ledgerDomainStore.readableSnapshots))
        #expect(store.activeSegments.map(\.id) == fresh.activeSegments.map(\.id))
    }

    private func byID(_ snapshots: some Sequence<LedgerSegmentSnapshot>) -> [UUID: LedgerSegmentSnapshot] {
        Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
    }
}
