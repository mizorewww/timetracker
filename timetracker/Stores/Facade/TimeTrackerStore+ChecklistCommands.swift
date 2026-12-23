import Foundation
import SwiftData

extension TimeTrackerStore {
    func checklistItems(for taskID: UUID) -> [ChecklistItem] {
        checklistDomainStore.items(for: taskID)
    }

    func checklistVisual(for item: ChecklistItem) -> ChecklistItemVisual? {
        checklistDomainStore.visual(for: item.id)
    }

    func checklistProgress(for taskID: UUID) -> ChecklistProgress {
        if let cached = rollupDomainStore.rollup(for: taskID)?.checklistProgress {
            return cached
        }
        let items = checklistItems(for: taskID)
        return ChecklistProgress(
            taskID: taskID,
            totalCount: items.count,
            completedCount: items.lazy.filter(\.isCompleted).count
        )
    }

    func rollup(for taskID: UUID) -> TaskRollup? {
        rollupDomainStore.rollup(for: taskID)
    }

    func forecastDisplayItems(limit: Int? = nil) -> [ForecastDisplayItem] {
        ForecastDisplayService.displayItems(
            tasks: tasks,
            rootTaskIDs: taskTreeIndexes.taskIDsToDisplayAsRoots,
            rollups: rollupDomainStore.taskRollups,
            limit: limit
        )
    }

    func forecastDisplayItem(for taskID: UUID) -> ForecastDisplayItem? {
        ForecastDisplayService.displayItem(
            for: taskID,
            tasks: tasks,
            rootTaskIDs: taskTreeIndexes.taskIDsToDisplayAsRoots,
            rollups: rollupDomainStore.taskRollups
        )
    }

    func addCountdownEvent() throws {
        try performStoreCommand(
            eventsForOutcome: { _ in [.countdownChanged] }
        ) { session in
            try StoreScopedCountdownCommandCoordinator(
                session: session
            ).add()
        }
    }

    func updateCountdownEvent(_ event: CountdownEvent, title: String? = nil, date: Date? = nil) throws {
        try performStoreCommand(
            eventsForOutcome: { _ in [.countdownChanged] },
            onError: handleStoreScopedCountdownError
        ) { session in
            try StoreScopedCountdownCommandCoordinator(
                session: session
            ).update(
                eventID: event.id,
                title: title,
                date: date
            )
        }
    }

    func deleteCountdownEvent(_ event: CountdownEvent) throws {
        try performStoreCommand(
            eventsForOutcome: { _ in [.countdownChanged] },
            onError: handleStoreScopedCountdownError
        ) { session in
            try StoreScopedCountdownCommandCoordinator(
                session: session
            ).delete(eventID: event.id)
        }
    }

    private func handleStoreScopedCountdownError(_ error: Error) {
        if error is StoreScopedCountdownMutationError {
            refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.countdown]))
        }
    }
}
