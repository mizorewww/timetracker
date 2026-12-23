import Foundation

/// Creates today's instances of daily tasks at each rule's day boundary and when
/// the system clock changes. Changed rules and tasks only move the boundary.
final class TaskRecurrenceScheduler {
    private struct Inputs: Equatable {
        let isWritable: Bool
        let taskRevision: UInt64
        let ruleMutationIDs: Set<UUID>
    }

    private let store: TimeTrackerStore
    private var observation: Task<Void, Never>?
    private var clockObservation: Task<Void, Never>?
    private var boundary: Task<Void, Never>?

    init(store: TimeTrackerStore) {
        self.store = store
    }

    func setRunning(_ isRunning: Bool) {
        guard isRunning != (observation != nil) else { return }
        guard isRunning else {
            for task in [observation, clockObservation, boundary] { task?.cancel() }
            observation = nil
            clockObservation = nil
            boundary = nil
            return
        }
        let store = store
        observation = Task { [weak self] in
            let changes = Observations {
                Inputs(
                    isWritable: store.effectivePersistenceWriteSafety == .ready,
                    taskRevision: store.taskReadModelRevision,
                    ruleMutationIDs: Set(store.taskRecurrenceRules.filter(\.isEnabled).map(\.clientMutationID))
                )
            }
            for await _ in changes { self?.scheduleNextBoundary() }
        }
        clockObservation = Task { [weak self] in
            for await _ in SystemClockChanges.stream() {
                store.materializeCurrentDailyTaskRecurrences()
                self?.scheduleNextBoundary()
            }
        }
    }

    private func scheduleNextBoundary() {
        boundary?.cancel()
        guard store.effectivePersistenceWriteSafety == .ready else { return }
        boundary = Task { [weak self, store] in
            var searchDate = Date()
            while let deadline = store.nextDailyTaskRecurrenceBoundary(after: searchDate) {
                do {
                    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                } catch { return }
                guard self != nil, store.effectivePersistenceWriteSafety == .ready else { return }
                let observedAt = max(Date(), deadline)
                store.materializeCurrentDailyTaskRecurrences(now: observedAt)
                // Search strictly after the boundary that just fired.
                searchDate = observedAt.addingTimeInterval(1)
            }
        }
    }
}
