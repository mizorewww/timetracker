import Foundation

extension TimeTrackerStore {
    /// The task whose page is showing.
    var openTask: TaskNode? {
        let route: TasksRoute? = switch desktopDestination {
        case .today: todayTaskRoute
        case .tasks: tasksRoute
        case .inbox, .pomodoro, .analytics: nil
        }
        return route.flatMap { task(for: $0.taskID) }.flatMap { isTaskVisible($0) ? $0 : nil }
    }

    /// The task to preselect where nobody chose one: the last one used.
    var defaultTask: TaskNode? {
        let lastTask = selectedTaskID.flatMap { task(for: latestTaskID(for: $0)) }
        if let lastTask, isTaskAvailableForTracking(lastTask) { return lastTask }
        return suggestedTasks.first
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
        chosenFocusTask = (taskID, isEarlierDay: latestTaskID(for: taskID) != taskID)
    }

    func selectTask(_ taskID: UUID, revealInToday: Bool = true) {
        selectedTaskID = taskID
        if revealInToday {
            tasksRoute = nil
            todayTaskRoute = nil
            desktopDestination = .today
        }
    }

    func openTaskDetail(_ taskID: UUID) {
        guard let route = prepareTaskDetailRoute(taskID) else { return }
        tasksRoute = route
        desktopDestination = .tasks
    }

    func openTodayTaskDetail(_ taskID: UUID) {
        guard let route = prepareTaskDetailRoute(taskID) else { return }
        todayTaskRoute = route
        desktopDestination = .today
    }

    func prepareTaskDetailRoute(_ taskID: UUID) -> TasksRoute? {
        guard isTaskDetailRouteValid(taskID) else { return nil }
        selectTask(taskID, revealInToday: false)
        return .detail(taskID: taskID)
    }

    /// Shows a page itself, not the task last opened from it.
    func showDestination(_ destination: DesktopDestination) {
        tasksRoute = nil
        if destination == .today { todayTaskRoute = nil }
        desktopDestination = destination
        destinationRequestCount += 1
    }

    func closeTaskDetailNavigation() {
        tasksRoute = nil
    }

    func closeTaskDetailNavigation(ifMatching taskID: UUID) {
        guard tasksRoute?.taskID == taskID else { return }
        tasksRoute = nil
    }

    func isTaskDetailRouteValid(_ taskID: UUID) -> Bool {
        guard let task = task(for: taskID) else { return false }
        return isTaskVisible(task)
    }

    func ancestorTaskIDs(for taskID: UUID) -> [UUID] {
        TaskTreeService.ancestorIDs(of: taskID, taskByID: taskByID)
    }
}
