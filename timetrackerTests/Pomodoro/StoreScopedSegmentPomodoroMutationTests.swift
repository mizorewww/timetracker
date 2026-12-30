import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct StoreScopedSegmentPomodoroMutationTests {
    @Test
    func aRunningRecordGivenToAnotherTaskLeavesItsSessionWithItsRun() throws {
        let context = try makeTestContext()
        let container = context.container
        let taskRepository = SwiftDataTaskRepository(context: context, deviceID: "fixture")
        let source = try makeTask("Source", repository: taskRepository)
        let target = try makeTask("Target", repository: taskRepository)
        let sessionStart = Date(timeIntervalSinceReferenceDate: 5_000_000)
        let fixture = try insertFixture(
            context: context,
            task: source,
            sessionStartedAt: sessionStart,
            activeSegmentStartedAt: sessionStart.addingTimeInterval(120),
            closedSegmentEnd: sessionStart.addingTimeInterval(60)
        )
        var draft = try makeDraft(segmentID: fixture.activeSegmentID, container: container)
        draft.taskID = target.id
        draft.startedAt = sessionStart.addingTimeInterval(90)
        draft.note = "Rebound session"

        let outcome = try makeCoordinator(
            container: container,
            now: sessionStart.addingTimeInterval(300)
        ).update(draft: draft, taskID: target.id)

        let freshContext = ModelContext(container)
        let timeRepo = timeRepository(freshContext)
        let moved = try #require(try timeRepo.segments(ids: [fixture.activeSegmentID]).first)
        let session = try #require(try timeRepo.sessions(ids: [moved.sessionID]).first)
        let run = try #require(try pomodoroRepository(freshContext).run(id: fixture.runID))
        #expect(moved.sessionID != fixture.sessionID)
        #expect(moved.taskID == target.id)
        #expect(try timeRepo.segments(sessionIDs: [fixture.sessionID]).map(\.taskID) == [source.id])
        #expect(try timeRepo.sessions(ids: [fixture.sessionID]).map(\.taskID) == [source.id])
        #expect(try timeRepo.sessions(ids: [fixture.sessionID]).first?.note == nil)
        #expect(session.taskID == target.id)
        #expect(session.titleSnapshot == target.title)
        #expect(session.note == "Rebound session")
        #expect(run.taskID == target.id)
        #expect(run.sessionID == moved.sessionID)
        #expect(run.clientMutationID != fixture.originalRunMutationID)
        #expect(
            Set(outcome.events.compactMap(\.recordTaskID)) == [source.id, target.id]
        )
    }

    @Test
    func closingShortActivePomodoroPreservesHistory() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try makeTask(
            "Short focus",
            repository: SwiftDataTaskRepository(context: context, deviceID: "fixture")
        )
        let startedAt = Date(timeIntervalSinceReferenceDate: 6_000_000)
        let fixture = try insertFixture(
            context: context,
            task: task,
            sessionStartedAt: startedAt,
            activeSegmentStartedAt: startedAt
        )
        var draft = try makeDraft(segmentID: fixture.activeSegmentID, container: container)
        let endedAt = startedAt.addingTimeInterval(60)
        draft.endedAt = endedAt
        draft.isActive = false

        _ = try makeCoordinator(container: container, now: endedAt)
            .update(draft: draft, taskID: task.id)

        let freshContext = ModelContext(container)
        let timeRepo = timeRepository(freshContext)
        let segment = try #require(try timeRepo.allSegments().first { $0.id == fixture.activeSegmentID })
        let run = try #require(try pomodoroRepository(freshContext).run(id: fixture.runID))
        #expect(segment.endedAt == endedAt)
        #expect(segment.deletedAt == nil)
        #expect(run.state == .cancelled)
        #expect(run.endedAt == endedAt)
        #expect(run.deletedAt == nil)
    }

    @Test
    func deletingActivePomodoroTombstonesWholeSession() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try makeTask(
            "Delete focus",
            repository: SwiftDataTaskRepository(context: context, deviceID: "fixture")
        )
        let startedAt = Date(timeIntervalSinceReferenceDate: 7_000_000)
        let fixture = try insertFixture(
            context: context,
            task: task,
            sessionStartedAt: startedAt,
            activeSegmentStartedAt: startedAt.addingTimeInterval(120),
            closedSegmentEnd: startedAt.addingTimeInterval(60)
        )
        let draft = try makeDraft(segmentID: fixture.activeSegmentID, container: container)

        let outcome = try makeCoordinator(
            container: container,
            now: startedAt.addingTimeInterval(180)
        ).delete(segmentID: fixture.activeSegmentID, expectedBaseline: draft.baseline)

        let rawContext = ModelContext(container)
        let segments = try rawContext.fetch(FetchDescriptor<TimeSegment>())
            .filter { $0.sessionID == fixture.sessionID }
        let session = try #require(
            try rawContext.fetch(FetchDescriptor<TimeSession>()).first { $0.id == fixture.sessionID }
        )
        let run = try #require(
            try rawContext.fetch(FetchDescriptor<PomodoroRun>()).first { $0.id == fixture.runID }
        )
        #expect(segments.count == 2)
        #expect(segments.allSatisfy { $0.deletedAt != nil })
        #expect(session.deletedAt != nil)
        #expect(run.state == .cancelled)
        #expect(run.deletedAt != nil)
        #expect(StoreRefreshPlanner.plan(after: outcome.events).scopes.isSuperset(of: [
            .ledgerVisible, .ledgerHistory, .pomodoro,
        ]))
    }

    /// Stopping a later round early must not take the finished rounds with it.
    @Test
    func stoppingLaterRoundEarlyKeepsCompletedRounds() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try makeTask(
            "Second round",
            repository: SwiftDataTaskRepository(context: context, deviceID: "fixture")
        )
        let startedAt = Date(timeIntervalSinceReferenceDate: 7_500_000)
        let fixture = try insertFixture(
            context: context,
            task: task,
            sessionStartedAt: startedAt,
            activeSegmentStartedAt: startedAt
        )
        let seededRun = try #require(try pomodoroRepository(context).run(id: fixture.runID))
        seededRun.targetRounds = 4
        seededRun.completedFocusRounds = 1
        try context.save()

        _ = try StoreScopedPomodoroCommandCoordinator(
            session: StoreMutationSession(container: container),
            nowProvider: { startedAt.addingTimeInterval(30) }
        ).cancel(phase: PomodoroPhaseToken(run: seededRun))

        let run = try #require(try pomodoroRepository(ModelContext(container)).run(id: fixture.runID))
        #expect(run.state == .cancelled)
        #expect(run.deletedAt == nil)
        #expect(run.completedFocusRounds == 1)
    }

    /// The Watch, a widget and another timer end a focus without a question.
    @Test
    func aShortFocusEndedByATimerCommandKeepsItsTime() throws {
        let context = try makeTestContext()
        let task = try makeTask(
            "Short", repository: SwiftDataTaskRepository(context: context, deviceID: "fixture")
        )
        let startedAt = Date(timeIntervalSinceReferenceDate: 7_600_000)
        let fixture = try insertFixture(
            context: context,
            task: task,
            sessionStartedAt: startedAt,
            activeSegmentStartedAt: startedAt
        )

        _ = try StoreScopedTimerCommandCoordinator(
            session: StoreMutationSession(container: context.container),
            nowProvider: { startedAt.addingTimeInterval(30) }
        ).stop(segmentID: fixture.activeSegmentID)

        let fresh = ModelContext(context.container)
        let segment = try #require(try timeRepository(fresh).segments(sessionIDs: [fixture.sessionID]).first)
        #expect(segment.deletedAt == nil)
        #expect(segment.endedAt == startedAt.addingTimeInterval(30))
        #expect(try pomodoroRepository(fresh).run(id: fixture.runID)?.state == .cancelled)
    }

    @Test
    func anEditorOpenedBeforeAnotherChangeCannotOverwriteIt() throws {
        let context = try makeTestContext()
        let container = context.container
        let task = try makeTask("Read", repository: SwiftDataTaskRepository(context: context, deviceID: "fixture"))
        let startedAt = Date(timeIntervalSinceReferenceDate: 8_000_000)
        let fixture = try insertFixture(
            context: context,
            task: task,
            sessionStartedAt: startedAt,
            activeSegmentStartedAt: startedAt
        )
        let coordinator = makeCoordinator(container: container, now: startedAt.addingTimeInterval(180))
        var first = try makeDraft(segmentID: fixture.activeSegmentID, container: container)
        var second = first
        first.startedAt = startedAt.addingTimeInterval(30)
        second.startedAt = startedAt.addingTimeInterval(60)

        _ = try coordinator.update(draft: first, taskID: task.id)

        #expect(throws: SegmentMutationError.staleDraft) {
            try coordinator.update(draft: second, taskID: task.id)
        }
        #expect(throws: SegmentMutationError.staleDraft) {
            try coordinator.delete(segmentID: fixture.activeSegmentID, expectedBaseline: second.baseline)
        }
        let stored = try #require(
            timeRepository(ModelContext(container)).segments(ids: [fixture.activeSegmentID]).first
        )
        #expect(stored.startedAt == first.startedAt)
        #expect(stored.deletedAt == nil)
    }

    private struct Fixture {
        let sessionID: UUID
        let activeSegmentID: UUID
        let runID: UUID
        let originalRunMutationID: UUID
    }

    private func insertFixture(
        context: ModelContext,
        task: TaskNode,
        sessionStartedAt: Date,
        activeSegmentStartedAt: Date,
        closedSegmentEnd: Date? = nil
    ) throws -> Fixture {
        let session = TimeSession(
            taskID: task.id,
            source: .pomodoro,
            deviceID: "fixture",
            startedAt: sessionStartedAt,
            titleSnapshot: task.title
        )
        let closedSegment = closedSegmentEnd.map { end in
            TimeSegment(
                sessionID: session.id,
                taskID: task.id,
                source: .pomodoro,
                deviceID: "fixture",
                startedAt: sessionStartedAt,
                endedAt: end
            )
        }
        let activeSegment = TimeSegment(
            sessionID: session.id,
            taskID: task.id,
            source: .pomodoro,
            deviceID: "fixture",
            startedAt: activeSegmentStartedAt
        )
        let run = PomodoroRun(
            taskID: task.id,
            focus: 25 * 60,
            breakSeconds: 5 * 60,
            targetRounds: 1,
            deviceID: "fixture"
        )
        run.sessionID = session.id
        run.startedAt = sessionStartedAt
        run.state = .focusing
        context.insert(session)
        if let closedSegment {
            context.insert(closedSegment)
        }
        context.insert(activeSegment)
        context.insert(run)
        try context.save()
        return Fixture(
            sessionID: session.id,
            activeSegmentID: activeSegment.id,
            runID: run.id,
            originalRunMutationID: run.clientMutationID
        )
    }

    private func makeDraft(segmentID: UUID, container: ModelContainer) throws -> SegmentEditorDraft {
        let context = ModelContext(container)
        let timeRepo = timeRepository(context)
        let segment = try #require(try timeRepo.segments(ids: [segmentID]).first)
        let session = try #require(try timeRepo.sessions(ids: [segment.sessionID]).first)
        let run = try pomodoroRepository(context).activeRuns().first {
            $0.sessionID == segment.sessionID
        }
        return SegmentEditorDraft(
            segment: segment,
            note: session.note ?? "",
            sessionMutationID: session.clientMutationID,
            pomodoroPhase: run.map(PomodoroPhaseToken.init)
        )
    }

    private func makeCoordinator(
        container: ModelContainer,
        now: Date
    ) -> StoreScopedSegmentCommandCoordinator {
        StoreScopedSegmentCommandCoordinator(
            session: StoreMutationSession(container: container),
            nowProvider: { now }
        )
    }

    private func makeTask(_ title: String, repository: SwiftDataTaskRepository) throws -> TaskNode {
        try repository.createTask(title: title, parentID: nil)
    }

    private func timeRepository(_ context: ModelContext) -> SwiftDataTimeTrackingRepository {
        SwiftDataTimeTrackingRepository(context: context, deviceID: "fixture")
    }

    private func pomodoroRepository(_ context: ModelContext) -> SwiftDataPomodoroRepository {
        SwiftDataPomodoroRepository(
            context: context,
            timeRepository: timeRepository(context),
            deviceID: "fixture"
        )
    }
}
