import Foundation

extension TimeTrackerStore {
    var selectedTask: TaskNode? {
        StoreSelectionCoordinator.selectedTask(selectedTaskID: selectedTaskID, taskByID: taskByID)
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
        StoreSelectionCoordinator.ancestorTaskIDs(for: taskID, taskByID: taskByID)
    }

    func affectedAncestorIDs(for taskID: UUID?, parentID: UUID? = nil) -> Set<UUID> {
        StoreSelectionCoordinator.affectedAncestorIDs(for: taskID, parentID: parentID, taskByID: taskByID)
    }
}
