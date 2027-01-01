import Foundation
import SwiftData
import Testing
@testable import timetracker
import UIKit

@Suite(.serialized)
@MainActor
struct AppCommandTests {
    @Test
    func timerCommandsFollowTheOpenTasksTimer() throws {
        let (scene, task) = try makeScene()
        let store = scene.store
        // A task the app chose by itself is not one the menu may act on.
        store.selectedTaskID = task
        for command in [AppCommand.startSelectedTask, .startPomodoro, .addSubtask, .archiveSelectedTask] {
            #expect(command.isEnabled(in: scene) == false)
        }

        store.openTaskDetail(task)
        #expect(AppCommand.startSelectedTask.isEnabled(in: scene))
        #expect(AppCommand.stopSelectedTask.isEnabled(in: scene) == false)
        #expect(AppCommand.archiveSelectedTask.isEnabled(in: scene))

        AppCommand.startSelectedTask.perform(in: scene)
        #expect(store.activeSegment(for: task) != nil)
        #expect(AppCommand.startSelectedTask.isEnabled(in: scene) == false)
        #expect(AppCommand.stopSelectedTask.isEnabled(in: scene))
        #expect(AppCommand.archiveSelectedTask.isEnabled(in: scene) == false)

        AppCommand.stopSelectedTask.perform(in: scene)
        #expect(store.activeSegment(for: task) == nil)
        #expect(scene.feedbackRouter.current == nil)
    }

    @Test
    func startPomodoroUsesTheFocusPagesPlanAndNeverReplacesARunningOne() throws {
        let (scene, task) = try makeScene()
        let store = scene.store
        store.showDestination(.pomodoro)
        let plan = try #require(store.focusPlans.last)
        #expect(plan != store.focusPlan)
        store.chosenFocusPlanID = plan.id

        #expect(AppCommand.startPomodoro.isEnabled(in: scene))
        AppCommand.startPomodoro.perform(in: scene)

        let run = try #require(store.activePomodoroRun)
        #expect(run.taskID == task)
        #expect(run.focusSecondsPlanned == plan.focusSeconds)
        #expect(run.targetRounds == plan.rounds)
        #expect(AppCommand.startPomodoro.isEnabled(in: scene) == false)
        store.openTaskDetail(task)
        #expect(AppCommand.startPomodoro.isEnabled(in: scene) == false)
    }

    @Test
    func anOpenSheetBlocksOnlyCommandsThatPresent() throws {
        let (scene, task) = try makeScene()
        scene.store.openTaskDetail(task)

        AppCommand.settings.perform(in: scene)

        guard case .settings? = scene.presentationRouter.sheet?.content else {
            Issue.record("The Settings command did not present Settings.")
            return
        }
        for command in [AppCommand.newTask, .addTime, .settings, .chooseTaskToStart, .addSubtask] {
            #expect(command.isEnabled(in: scene) == false)
        }
        #expect(AppCommand.startSelectedTask.isEnabled(in: scene))
    }

    @Test
    func addingTimeOffersAnArchivedTaskButNotOneThatIsGone() throws {
        let (scene, task) = try makeScene()
        let other = try SwiftDataTaskRepository(context: #require(scene.store.modelContext), deviceID: "seed")
            .createTask(title: "Writing", parentID: nil).id
        try scene.store.refresh()
        try scene.store.archiveTasks(taskIDs: [task])

        func offeredTask(for taskID: UUID?) -> UUID? {
            scene.presentationRouter.presentManualTime(taskID: taskID, using: scene.store)
            guard case let .manualTime(draft, _)? = scene.presentationRouter.sheet?.content else { return nil }
            scene.presentationRouter.sheet = nil
            return draft.taskID
        }
        #expect(offeredTask(for: task) == task)
        #expect(offeredTask(for: UUID()) == nil)
        #expect(offeredTask(for: other) == other)
        #expect(offeredTask(for: nil) == other)
    }

    @Test
    func destinationCommandsLeaveTheOpenTask() throws {
        let (scene, task) = try makeScene()
        let store = scene.store
        store.openTaskDetail(task)
        #expect(store.openTask?.id == task)

        AppCommand.showTasks.perform(in: scene)
        #expect(store.openTask == nil)
        #expect(store.desktopDestination == .tasks)

        store.openTaskDetail(task, in: .today)
        AppCommand.showToday.perform(in: scene)
        #expect(store.openTask == nil)
        #expect(store.desktopDestination == .today)

        // The page a task was opened from is the one to go back to.
        store.openTaskDetail(task, in: .analytics)
        #expect(store.desktopDestination == .analytics)
        #expect(store.openTask?.id == task)
        AppCommand.showAnalytics.perform(in: scene)
        #expect(store.openTask == nil)
        #expect(store.desktopDestination == .analytics)
    }

    /// A menu item reaches its command through the scene's root controller.
    @Test
    func menuItemsAreValidatedAndRunByTheScene() throws {
        let (scene, _) = try makeScene()
        let root = RootViewController(context: scene)
        root.showContent()
        let action = #selector(RootViewController.performAppCommand)
        func item(_ command: AppCommand) -> UICommand {
            let item = UICommand(title: "", action: action, propertyList: command.rawValue)
            root.validate(item)
            return item
        }

        #expect(root.canPerformAction(action, withSender: nil))
        #expect(item(.startSelectedTask).attributes.contains(.disabled))
        #expect(item(.newTask).attributes.contains(.disabled) == false)

        root.performAppCommand(item(.newTask))

        guard case .taskEditor? = scene.presentationRouter.sheet?.content else {
            Issue.record("New Task did not open the task editor.")
            return
        }
        #expect(item(.newTask).attributes.contains(.disabled))
    }

    private func makeScene() throws -> (SceneContext, taskID: UUID) {
        let context = try makeTestContext()
        let task = try SwiftDataTaskRepository(context: context, deviceID: "seed")
            .createTask(title: "Reading", parentID: nil)
        let store = TimeTrackerStore()
        try store.configureIfNeeded(context: context)
        store.selectedTaskID = nil
        return (SceneContext(testing: store), task.id)
    }
}
