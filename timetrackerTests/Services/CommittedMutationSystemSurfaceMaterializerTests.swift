import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct CommittedMutationSystemSurfaceMaterializerTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test
    func materializeProjectsTheCommittedRunningTimerToEverySurface() async throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Running task", parentID: nil, deviceID: "fixture")
        let session = TimeSession(
            taskID: task.id,
            source: .timer,
            deviceID: "fixture",
            startedAt: now.addingTimeInterval(-600)
        )
        let segment = TimeSegment(
            sessionID: session.id,
            taskID: task.id,
            source: .timer,
            deviceID: "fixture",
            startedAt: now.addingTimeInterval(-600)
        )
        context.insert(task)
        context.insert(session)
        context.insert(segment)
        try context.save()

        let materialization = try await CommittedMutationSystemSurfaceMaterializer(
            modelContainer: context.container
        )
        .materialize(now: now)

        #expect(materialization.widgetSnapshot.generatedAt == now)
        #expect(materialization.widgetSnapshot.activeTimers.map(\.taskID) == [task.id])
        #expect(materialization.widgetSnapshot.activeTimers.map(\.title) == ["Running task"])
        #expect(materialization.watchSnapshot.activeTimers.map(\.taskID) == [task.id])
        let liveActivity = materialization.liveActivity
        guard case let .active(segmentID, state) = liveActivity else {
            Issue.record("A committed running segment must project an active Live Activity")
            return
        }
        #expect(segmentID == segment.id.uuidString)
        #expect(state.taskTitle == "Running task")
        #expect(state.startedAt == segment.startedAt)
    }

    @Test
    func theRunningPomodorosPhaseEndIsAnnounced() async throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Reading", parentID: nil, deviceID: "fixture")
        context.insert(task)
        try context.save()
        let start = Date()
        let coordinator = StoreScopedPomodoroCommandCoordinator(
            session: StoreMutationSession(container: context.container), nowProvider: { start }
        )
        _ = try coordinator.start(
            taskID: task.id, focusSeconds: 1500, breakSeconds: 300, longBreakSeconds: nil, targetRounds: 2
        )
        func materialize(after seconds: TimeInterval) async throws -> CommittedMutationSystemProjectionMaterialization {
            try await CommittedMutationSystemSurfaceMaterializer(modelContainer: context.container)
                .materialize(now: start + seconds)
        }
        func phaseEnd(after seconds: TimeInterval) async throws -> PomodoroPhaseEnd? {
            try await materialize(after: seconds).phaseEnd
        }

        let end = try #require(await phaseEnd(after: 60))
        #expect(end.taskTitle == "Reading")
        #expect(end.date == start + 1500)
        #expect(try await phaseEnd(after: 1501) == nil)
        // The surfaces stop counting there, also before the app closes the focus.
        for seconds in [60.0, 1501] {
            let surfaces = try await materialize(after: seconds)
            #expect(surfaces.widgetSnapshot.activeTimers.map(\.endsAt) == [start + 1500])
            #expect(surfaces.watchSnapshot.activeTimers.map(\.endsAt) == [start + 1500])
            guard case let .active(_, timer) = surfaces.liveActivity else {
                Issue.record("A focus has a Live Activity")
                return
            }
            #expect(timer.endsAt == start + 1500)
        }

        let run = try #require(ModelContext(context.container).fetch(FetchDescriptor<PomodoroRun>()).first)
        _ = try coordinator.cancel(phase: PomodoroPhaseToken(run: run))
        #expect(try await phaseEnd(after: 60) == nil)
    }

    @Test
    func materializeIgnoresSegmentsWhoseSessionDisagreesWithTheCommittedTask() async throws {
        let context = try makeTestContext()
        let task = TaskNode(title: "Owning task", parentID: nil, deviceID: "fixture")
        let otherTask = TaskNode(title: "Other task", parentID: nil, deviceID: "fixture")
        let session = TimeSession(
            taskID: task.id,
            source: .timer,
            deviceID: "fixture",
            startedAt: now.addingTimeInterval(-600)
        )
        let readableSegment = TimeSegment(
            sessionID: session.id,
            taskID: task.id,
            source: .timer,
            deviceID: "fixture",
            startedAt: now.addingTimeInterval(-600)
        )
        let sessionMismatchedSegment = TimeSegment(
            sessionID: session.id,
            taskID: otherTask.id,
            source: .timer,
            deviceID: "fixture",
            startedAt: now.addingTimeInterval(-300)
        )
        let sessionlessSegment = TimeSegment(
            sessionID: UUID(),
            taskID: task.id,
            source: .timer,
            deviceID: "fixture",
            startedAt: now.addingTimeInterval(-300)
        )
        context.insert(task)
        context.insert(otherTask)
        context.insert(session)
        context.insert(readableSegment)
        context.insert(sessionMismatchedSegment)
        context.insert(sessionlessSegment)
        try context.save()

        let materialization = try await CommittedMutationSystemSurfaceMaterializer(
            modelContainer: context.container
        )
        .materialize(now: now)

        #expect(materialization.widgetSnapshot.activeTimers.map(\.id) == [readableSegment.id])
        let liveActivity = materialization.liveActivity
        guard case let .active(segmentID, _) = liveActivity else {
            Issue.record("The readable segment must remain the projected timer")
            return
        }
        #expect(segmentID == readableSegment.id.uuidString)
    }

    @Test
    func usageRankingOnlyCountsTheRecentActivityWindow() async throws {
        let context = try makeTestContext()
        let staleTask = TaskNode(title: "Stale", parentID: nil, deviceID: "fixture")
        let recentTask = TaskNode(title: "Recent", parentID: nil, deviceID: "fixture")
        context.insert(staleTask)
        context.insert(recentTask)
        let windowDays = CommittedMutationSystemSurfaceMaterializer.activityWindowDays
        let staleStart = now.addingTimeInterval(-Double(windowDays + 30) * 86400)
        for offset in 0 ..< 3 {
            insertClosedSegment(
                taskID: staleTask.id,
                startedAt: staleStart.addingTimeInterval(Double(offset) * 3600),
                context: context
            )
        }
        insertClosedSegment(
            taskID: recentTask.id,
            startedAt: now.addingTimeInterval(-86400),
            context: context
        )
        try context.save()

        let materialization = try await CommittedMutationSystemSurfaceMaterializer(
            modelContainer: context.container
        )
        .materialize(now: now)

        #expect(materialization.watchSnapshot.recentTasks.map(\.taskID) == [
            recentTask.id,
            staleTask.id,
        ])
        #expect(materialization.widgetSnapshot.recentTasks.first?.taskID == recentTask.id)
    }

    @Test
    func quickStartBeginsWithThePinnedTasksOnEverySurface() async throws {
        let context = try makeTestContext()
        let used = TaskNode(title: "Used", parentID: nil, deviceID: "fixture")
        let pinned = TaskNode(title: "Pinned", parentID: nil, deviceID: "fixture")
        context.insert(used)
        context.insert(pinned)
        insertClosedSegment(taskID: used.id, startedAt: now.addingTimeInterval(-86400), context: context)
        try context.save()
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        try store.setQuickStartTaskIDs([pinned.id])

        let surfaces = try await CommittedMutationSystemSurfaceMaterializer(modelContainer: context.container)
            .materialize(now: now)

        #expect(surfaces.widgetSnapshot.recentTasks.map(\.taskID) == [pinned.id, used.id])
        #expect(surfaces.watchSnapshot.recentTasks.sorted { ($0.quickStartRank ?? .max) < ($1.quickStartRank ?? .max) }
            .map(\.taskID) == [pinned.id, used.id])
    }

    private func insertClosedSegment(
        taskID: UUID,
        startedAt: Date,
        context: ModelContext
    ) {
        let session = TimeSession(
            taskID: taskID,
            source: .timer,
            deviceID: "fixture",
            startedAt: startedAt
        )
        context.insert(session)
        context.insert(TimeSegment(
            sessionID: session.id,
            taskID: taskID,
            source: .timer,
            deviceID: "fixture",
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(600)
        ))
    }
}
