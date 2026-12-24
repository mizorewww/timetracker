import Foundation
import SwiftData

extension TimeTrackerStore {
    func refreshQuietly() {
        do {
            try refresh()
        } catch {
            logUnpresentedFailure("Refresh", error)
        }
    }

    func refreshForForeground() async {
        // Persistent history names what changed while the app was away;
        // reconciling Pomodoro re-converges today's window and live timers.
        if needsFullRefresh {
            refreshQuietly()
        } else {
            refreshChangesSinceLastCatchUp()
        }
        materializeCurrentDailyTaskRecurrences()
        reconcileActivePomodoro()
        // A Shortcut may have added an item without asking for one.
        autoSuggestInboxItemsIfNeeded()
        enqueueCommittedMutationSystemProjections(
            events: [.fullSync]
        )
        if AppCloudSync.checksCloudAccountAutomatically {
            await refreshCloudAccountStatus()
        }
    }

    func refreshCloudAccountStatus() async {
        let requestID = UUID()
        cloudAccountCheckRequestID = requestID
        let outcome = await AppCloudSync.checkAccountStatus()
        if cloudAccountCheckRequestID == requestID {
            cloudAccountCheck = outcome
        }
    }

    func refresh() throws {
        try refresh(plan: StoreRefreshPlanner.plan(after: [.fullSync]))
        needsFullRefresh = false
    }

    func refresh(plan: StoreRefreshPlan) throws {
        try StoreRefreshCoordinator.refresh(self, plan: plan)
    }

    func validateSelectedTask() {
        if selectedTaskID == nil {
            selectedTaskID = preferredTaskIDForSelection()
        } else if let selectedTaskID, isTaskDetailRouteValid(selectedTaskID) == false {
            self.selectedTaskID = preferredTaskIDForSelection()
        }

        if let detailTaskID = tasksRoute?.taskID,
           isTaskDetailRouteValid(detailTaskID) == false
        {
            tasksRoute = nil
        }
        if let detailTaskID = todayTaskRoute?.taskID,
           isTaskDetailRouteValid(detailTaskID) == false
        {
            todayTaskRoute = nil
        }
    }
}
