import Foundation
import SwiftData
import Testing
@testable import timetracker

@Suite(.serialized)
@MainActor
struct TaskRecurrenceWorkEligibilityTests {
    /// Two devices can generate the same day before they sync. The one that was
    /// offline must not undo what the other did with the task since.
    @Test
    func generatingLateNeverOutranksAnEarlierEdit() throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        let generated = try #require(
            try context.fetch(FetchDescriptor<TaskNode>()).first { $0.id == fixture.generatedTaskID }
        )

        #expect(try generated.updatedAt == date(year: 2026, month: 7, day: 20, hour: 0))
        #expect(generated.updatedAt < fixture.now)
    }

    @Test
    func aDeletedTaskOfTodayIsNotGeneratedAgain() throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        for task in try context.fetch(FetchDescriptor<TaskNode>()) where task.id == fixture.generatedTaskID {
            task.deletedAt = fixture.now
        }
        try context.save()

        #expect(try generateToday(in: fixture.container, now: fixture.now).isEmpty)
        #expect(
            try generateToday(in: fixture.container, now: fixture.now.addingTimeInterval(86400)).count == 1
        )
    }

    @Test
    func activePomodoroBlocksRecurrenceTemplateCreationWhileCompletedHistoryAllowsIt() throws {
        let context = try makeTestContext()
        let activeTask = try SwiftDataTaskRepository(
            context: context,
            deviceID: "seed"
        ).createTask(title: "Active focus", parentID: nil)
        let completedTask = try SwiftDataTaskRepository(
            context: context,
            deviceID: "seed"
        ).createTask(title: "Past focus", parentID: nil)
        try context.save()
        let now = try date(year: 2026, month: 8, day: 2, hour: 12)

        let activeRun = PomodoroRun(taskID: activeTask.id, deviceID: "pomodoro")
        activeRun.state = .focusing
        let completedRun = PomodoroRun(taskID: completedTask.id, deviceID: "pomodoro")
        completedRun.state = .completed
        completedRun.endedAt = now
        context.insert(activeRun)
        context.insert(completedRun)
        try context.save()

        #expect(throws: TaskRecurrenceMutationError.templateHasActiveWork) {
            try saveRule(for: activeTask.id, startDayKey: "2026-08-02", in: context.container, now: now)
        }
        #expect(
            try saveRule(for: completedTask.id, startDayKey: "2026-08-02", in: context.container, now: now).count == 1
        )
    }

    @Test
    func pausedRuleAndStagedOccurrenceStillProtectTemplateFromDirectWork() throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        let repository = SwiftDataTaskRepository(
            context: context,
            deviceID: "eligibility"
        )
        let rule = try #require(try repository.taskRecurrenceRules().first)
        rule.isEnabled = false
        try context.save()

        #expect(try repository.directWorkTask(id: fixture.templateTaskID) == nil)
        rule.deletedAt = fixture.now
        try context.save()
        // Occurrence still claims the template even after the rule is tombstoned.
        #expect(try repository.directWorkTask(id: fixture.templateTaskID) == nil)
        #expect(try repository.directWorkTask(id: fixture.generatedTaskID)?.id == fixture.generatedTaskID)
    }

    @Test
    func restoringADailyTaskCreatesTodaysTask() throws {
        let context = try makeTestContext()
        let template = TaskNode(title: "Daily", parentID: nil, deviceID: "seed")
        template.archivedAt = Date() - 86400
        context.insert(template)
        context.insert(TaskRecurrenceRule(
            templateTaskID: template.id,
            startDayKey: "2026-01-01",
            timeZoneIdentifier: TimeZone.current.identifier,
            deviceID: "seed"
        ))
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        #expect(store.tasks.contains { $0.parentID == template.id } == false)

        try store.unarchiveTask(taskID: template.id)

        #expect(store.tasks.filter { $0.parentID == template.id }.count == 1)
    }

    /// The rule may sync after the tasks it made.
    @Test
    func aTemplateWithoutItsRuleStaysBlockedWhenAnotherTaskChanges() throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        for rule in try context.fetch(FetchDescriptor<TaskRecurrenceRule>()) { context.delete(rule) }
        let other = TaskNode(title: "Other", parentID: nil, deviceID: "seed")
        context.insert(other)
        try context.save()
        let store = makeTestStore()
        try store.configureIfNeeded(context: context)
        #expect(try store.isTaskAvailableForTracking(#require(store.task(for: fixture.templateTaskID))) == false)

        var draft = try store.editorDraft(for: #require(store.task(for: other.id)))
        draft.title = "Renamed"
        guard case .saved = store.saveTaskDraftResult(draft) else {
            Issue.record("The other task could not be saved")
            return
        }

        #expect(try store.isTaskAvailableForTracking(#require(store.task(for: fixture.templateTaskID))) == false)
    }

    @Test
    func timerPomodoroAndManualTimeRejectTemplateAndAcceptGeneratedOccurrence() throws {
        let fixture = try makeFixture()
        let timer = StoreScopedTimerCommandCoordinator(
            session: .testHarness(fixture.container),
            deviceID: "timer",
            nowProvider: { fixture.now }
        )

        #expect(throws: SystemActionCommandError.taskNotFound) {
            _ = try timer.start(taskID: fixture.templateTaskID)
        }
        let timerOutcome = try timer.start(taskID: fixture.generatedTaskID)
        #expect(timerOutcome.segmentID != nil)
        _ = try timer.stop(segmentID: timerOutcome.segmentID)

        let pomodoro = StoreScopedPomodoroCommandCoordinator(
            session: .testHarness(fixture.container),
            deviceID: "pomodoro",
            nowProvider: { fixture.now }
        )
        #expect(throws: SystemActionCommandError.taskNotFound) {
            _ = try pomodoro.start(
                taskID: fixture.templateTaskID,
                focusSeconds: 1500,
                breakSeconds: 300,
                longBreakSeconds: nil,
                targetRounds: 2
            )
        }
        let focus = try pomodoro.start(
            taskID: fixture.generatedTaskID,
            focusSeconds: 1500,
            breakSeconds: 300,
            longBreakSeconds: nil,
            targetRounds: 2
        )
        #expect(focus.segmentID != nil)

        let timeRepository = SwiftDataTimeTrackingRepository(
            context: ModelContext(fixture.container),
            deviceID: "manual",
            nowProvider: { fixture.now }
        )
        #expect(throws: TimeTrackingRepositoryError.taskUnavailable) {
            _ = try timeRepository.addManualSegment(
                taskID: fixture.templateTaskID,
                startedAt: fixture.now.addingTimeInterval(-120),
                endedAt: fixture.now.addingTimeInterval(-60),
                note: nil
            )
        }
        let manual = try timeRepository.addManualSegment(
            taskID: fixture.generatedTaskID,
            startedAt: fixture.now.addingTimeInterval(-120),
            endedAt: fixture.now.addingTimeInterval(-60),
            note: nil
        )
        #expect(manual.taskID == fixture.generatedTaskID)
    }

    @Test
    func aRuleStartsOnItsDayPausesAndCopiesTheQuantityGoal() throws {
        let context = try makeTestContext()
        let container = context.container
        let template = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Read daily", parentID: nil)
        try context.save()
        context.insert(TaskQuantityGoal(taskID: template.id, targetAmount: 30, unitLabel: "pages", deviceID: "seed"))
        try context.save()
        let dayBefore = try date(year: 2026, month: 8, day: 1, hour: 12)
        let startDay = try date(year: 2026, month: 8, day: 2, hour: 12)
        let key = "2026-08-02"

        #expect(try saveRule(for: template.id, startDayKey: key, in: container, now: dayBefore).isEmpty)
        #expect(
            try saveRule(for: template.id, isEnabled: false, startDayKey: key, in: container, now: dayBefore).isEmpty
        )
        #expect(try generateToday(in: container, now: startDay).isEmpty)

        let resumed = try saveRule(for: template.id, startDayKey: key, in: container, now: startDay)

        #expect(resumed.count == 1)
        let taskID = TaskProgressIdentity.generatedTaskID(
            ruleID: TaskProgressIdentity.recurrenceRuleID(templateTaskID: template.id),
            dayKey: key
        )
        let goal = try #require(
            try ModelContext(container).fetch(FetchDescriptor<TaskQuantityGoal>()).first { $0.taskID == taskID }
        )
        #expect(goal.targetAmount == 30)
        #expect(goal.unitLabel == "pages")
        #expect(throws: TaskRecurrenceMutationError.immutableRuleConfiguration) {
            try saveRule(for: template.id, startDayKey: "2026-08-03", in: container, now: startDay)
        }
    }
}

private extension TaskRecurrenceWorkEligibilityTests {
    struct Fixture {
        let container: ModelContainer
        let templateTaskID: UUID
        let generatedTaskID: UUID
        let now: Date
    }

    func makeFixture() throws -> Fixture {
        let context = try makeTestContext()
        let template = try SwiftDataTaskRepository(
            context: context,
            deviceID: "seed"
        ).createTask(
            title: "Daily push-ups",
            parentID: nil,
            colorHex: nil,
            iconName: nil
        )
        try context.save()
        let now = try date(year: 2026, month: 7, day: 20, hour: 12)
        try saveRule(for: template.id, startDayKey: "2026-07-20", in: context.container, now: now)
        return Fixture(
            container: context.container,
            templateTaskID: template.id,
            generatedTaskID: TaskProgressIdentity.generatedTaskID(
                ruleID: TaskProgressIdentity.recurrenceRuleID(templateTaskID: template.id),
                dayKey: "2026-07-20"
            ),
            now: now
        )
    }

    func date(year: Int, month: Int, day: Int, hour: Int) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Singapore"))
        return try #require(
            calendar.date(
                from: DateComponents(year: year, month: month, day: day, hour: hour)
            )
        )
    }

    @discardableResult
    func saveRule(
        for templateTaskID: UUID,
        isEnabled: Bool = true,
        startDayKey: String,
        in container: ModelContainer,
        now: Date
    ) throws -> Set<StoreDomainEvent> {
        try StoreMutationSession.testHarness(container).withFreshMutationContext {
            try TaskRecurrenceService(context: $0, deviceID: "recurrence", now: now).save(
                TaskDailyRecurrenceDraft(
                    isEnabled: isEnabled,
                    startDayKey: startDayKey,
                    timeZoneIdentifier: "Asia/Singapore"
                ),
                templateTaskID: templateTaskID
            )
        }
    }

    func generateToday(in container: ModelContainer, now: Date) throws -> Set<StoreDomainEvent> {
        try StoreMutationSession.testHarness(container).withFreshMutationContext {
            try TaskRecurrenceService(context: $0, deviceID: "recurrence", now: now).generateToday()
        }
    }
}
