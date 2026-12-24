import Foundation
import SwiftData

extension TimeTrackerStore {
    func checklistItems(for taskID: UUID) -> [ChecklistItem] {
        checklistDomainStore.items(for: taskID)
    }

    func checklistVisual(for item: ChecklistItem) -> ChecklistItemVisual? {
        checklistDomainStore.visual(for: item.id)
    }

    /// What a row shows of a task's checklist. Nobody ticks off the one of a
    /// daily task itself.
    func checklistProgress(for task: TaskNode) -> ChecklistProgress? {
        guard let progress = rollup(for: task.id)?.checklistProgress, progress.totalCount > 0,
              isTaskRecurrenceTemplate(task) == false else { return nil }
        return progress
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
