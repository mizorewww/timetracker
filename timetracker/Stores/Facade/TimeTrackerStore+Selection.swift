import Foundation

extension TimeTrackerStore {
    /// The task whose page is showing.
    var openTask: TaskNode? {
        openTaskPaths[desktopDestination]?.last.flatMap(task(for:)).flatMap { isTaskVisible($0) ? $0 : nil }
    }

    /// The task timed from that page.
    var openWorkTask: TaskNode? {
        openTask.map { rowActionTarget(for: $0).actionTask }
    }

    /// The task to preselect where nobody chose one: the one that is timed, or the last one used.
    var defaultTask: TaskNode? {
        [activeSegments.current?.taskID, selectedTaskID.map(latestTaskID)]
            .compactMap { $0.flatMap(task(for:)) }
            .first(where: isTaskAvailableForTracking) ?? suggestedTasks.first
    }

    /// The task the Focus page offers.
    var focusTask: TaskNode? {
        let chosen = chosenFocusTask
            .map { $0.isEarlierDay ? $0.taskID : latestTaskID(for: $0.taskID) }
            .flatMap(task(for:))
        if let chosen, isTaskAvailableForTracking(chosen) { return chosen }
        return defaultTask
    }

    var focusPlans: [PomodoroPlan] {
        let plans = preferences.pomodoroPlans.map { $0.normalized() }
        return plans.isEmpty ? PomodoroPlan.defaultPlans : plans
    }

    var focusPlan: PomodoroPlan {
        let plans = focusPlans
        return plans.first { $0.id == chosenFocusPlanID } ?? plans[0]
    }

    func chooseFocusTask(_ taskID: UUID) {
        chosenFocusTask = FocusTaskChoice(taskID: taskID, isEarlierDay: latestTaskID(for: taskID) != taskID)
    }

    func selectTask(_ taskID: UUID, revealInToday: Bool = true) {
        selectedTaskID = taskID
        if revealInToday {
            openTaskPaths = [:]
            desktopDestination = .today
        }
    }

    /// Opens a task on the page it was chosen on, so that going back returns
    /// there. A task chosen on another task's page opens above that one.
    /// `dayKey` is the day it was chosen on, which a repeating task shows when that is still to come.
    func openTaskDetail(
        _ taskID: UUID, in destination: DesktopDestination = .tasks, fromTask parentID: UUID? = nil, on dayKey: String? = nil
    ) {
        guard isTaskDetailRouteValid(taskID) else { return }
        openedDay = dayKey
        selectTask(taskID, revealInToday: false)
        let path = openTaskPaths[destination] ?? []
        if parentID != nil, let open = path.firstIndex(of: taskID) {
            // Back to a page that is open below.
            openTaskPaths[destination] = Array(path[...open])
        } else {
            openTaskPaths[destination] = (path.firstIndex { $0 == parentID }.map { Array(path[...$0]) } ?? []) + [taskID]
        }
        desktopDestination = destination
    }

    /// A page chosen in the sidebar or the menu is as it was left. A task open
    /// on the Tasks page has a row of its own in the sidebar, so the row of the
    /// page always leads to the list.
    func chooseDestination(_ destination: DesktopDestination) {
        if destination == desktopDestination || destination == .tasks {
            showDestination(destination)
        } else {
            desktopDestination = destination
        }
    }

    /// Shows a page itself, not the task last opened from it. Asking for the
    /// page that is open returns it to its start.
    func showDestination(_ destination: DesktopDestination) {
        openTaskPaths[destination] = nil
        if desktopDestination == destination { returnsToStart[destination, default: 0] += 1 }
        desktopDestination = destination
    }

    func isTaskDetailRouteValid(_ taskID: UUID) -> Bool {
        guard let task = task(for: taskID) else { return false }
        return isTaskVisible(task)
    }

    func ancestorTaskIDs(for taskID: UUID) -> [UUID] {
        TaskTreeService.ancestorIDs(of: taskID, parentIDs: taskTreeIndexes.parentIDs)
    }
}
