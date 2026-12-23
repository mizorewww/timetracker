import Foundation
import OSLog
import SwiftData

private enum UnpresentedFailureDiagnostics {
    static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "UnpresentedFailure"
    )
}

extension TimeTrackerStore {
    enum StoreError: LocalizedError {
        case notConfigured
        case taskSelectionRequired
        case pomodoroTaskSelectionRequired
        case invalidTimeRange
        case taskCategoryNameRequired
        case invalidInboxSuggestion
        case taskTrackingUnavailable
        case llmConfigurationIncomplete

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                "TimeTrackerStore has not been configured with a ModelContext."
            case .taskSelectionRequired:
                Self.localized("task.selectRequired")
            case .pomodoroTaskSelectionRequired:
                Self.localized("task.selectBeforePomodoro")
            case .invalidTimeRange:
                Self.localized("time.endAfterStart")
            case .taskCategoryNameRequired:
                Self.localized("taskCategory.nameRequired")
            case .invalidInboxSuggestion:
                Self.localized("inbox.suggestion.error.noValidTask")
            case .taskTrackingUnavailable:
                Self.localized("task.archived.trackingUnavailable")
            case .llmConfigurationIncomplete:
                Self.localized("settings.llm.needsSetup")
            }
        }

        private static func localized(_ key: String) -> String {
            NSLocalizedString(key, comment: "")
        }
    }

    /// The mutation session for the configured store, or
    /// `StoreError.notConfigured` when the store has not been configured yet.
    func requireMutationSession() throws -> StoreMutationSession {
        guard let modelContext else { throw StoreError.notConfigured }
        return StoreMutationSession(
            container: modelContext.container,
            writeAuthorization: writeAuthorization
        )
    }

    /// Logs a failure that has no initiating view to present it: lifecycle,
    /// sync and timer work that the next pass retries.
    func logUnpresentedFailure(_ operation: String, _ error: Error) {
        UnpresentedFailureDiagnostics.logger.error(
            "\(operation, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
        )
    }

    /// Read-model refreshes run after a command already committed, or while
    /// converging after a rejected one. Their failure never changes the
    /// command's result and the next refresh retries, so it is only logged.
    func logReadModelRefreshFailure(_ error: Error) {
        logUnpresentedFailure("Read-model refresh", error)
    }

    /// Runs a convergence refresh whose failure must not change a command's
    /// result; see `logReadModelRefreshFailure`.
    func refreshLoggingFailure(plan: StoreRefreshPlan) {
        do {
            try refresh(plan: plan)
        } catch {
            logReadModelRefreshFailure(error)
        }
    }

    /// Shared tail for store-scoped command methods: resolves the configured
    /// mutation session, runs the command, applies `finish` to the committed
    /// outcome, and rethrows any failure to the caller. Pass `onError` when the
    /// domain must converge stale read models before the error propagates.
    @discardableResult
    func performStoreCommand<Outcome>(
        onError: ((Error) -> Void)? = nil,
        command: (StoreMutationSession) throws -> Outcome,
        finish: (Outcome) throws -> Void
    ) throws -> Outcome {
        try performStoreCommand(
            onError: onError,
            command: command,
            finishResult: { outcome in
                try finish(outcome)
                return outcome
            }
        )
    }

    /// `performStoreCommand` variant whose committed outcome maps to the
    /// command's own result (for example a timer command's subject lookup).
    @discardableResult
    func performStoreCommand<Outcome, Result>(
        onError: ((Error) -> Void)? = nil,
        command: (StoreMutationSession) throws -> Outcome,
        finishResult: (Outcome) throws -> Result
    ) throws -> Result {
        do {
            return try finishResult(command(requireMutationSession()))
        } catch {
            onError?(error)
            throw error
        }
    }

    /// Common store-scoped finish: publish the events carried by the
    /// committed outcome.
    @discardableResult
    func performStoreCommand<Outcome>(
        eventsForOutcome: (Outcome) -> Set<StoreDomainEvent>,
        onError: ((Error) -> Void)? = nil,
        command: (StoreMutationSession) throws -> Outcome
    ) throws -> Outcome {
        try performStoreCommand(onError: onError, command: command) { outcome in
            finishStoreScopedMutation(events: eventsForOutcome(outcome))
        }
    }

    /// Runs a timer, Pomodoro or record command and refreshes this scene from
    /// what it changed. When it changed nothing or was refused, the scene was
    /// showing something outdated, so it re-reads its tasks and timers.
    @discardableResult
    func performLedgerCommand(
        _ command: (StoreMutationSession) throws -> LedgerCommandResult
    ) throws -> LedgerCommandResult {
        let result: LedgerCommandResult
        do {
            result = try command(requireMutationSession())
        } catch {
            refreshStoreScopedTimerReadModels(includingTasks: true)
            throw error
        }
        guard result.events.isEmpty == false else {
            refreshStoreScopedTimerReadModels(includingTasks: true)
            return result
        }
        // The command may have used a task that this scene has not loaded yet.
        let taskIDs = StoreRefreshPlanner.plan(after: result.events).directlyAffectedTaskIDs
        if taskIDs.contains(where: { taskByID[$0] == nil }) {
            refreshLoggingFailure(plan: StoreRefreshPlan(scopes: [.tasks]))
        }
        finishStoreScopedMutation(events: result.events)
        return result
    }

    /// Refreshes the scene and schedules projection work for a mutation that
    /// committed in a sibling context under the store-scoped lock. Empty
    /// events represent a canonical no-op and do not enqueue a generation.
    func finishStoreScopedMutation(
        events: Set<StoreDomainEvent>
    ) {
        guard events.isEmpty == false else { return }
        finishCommittedMutation(
            events: events
        )
    }

    /// Converges scene read models after another context may have changed the
    /// timer set before this locked command entered. This is refresh-only work:
    /// it must not advance the durable sync generation or change command success.
    func refreshStoreScopedTimerReadModels(includingTasks: Bool = false) {
        do {
            var scopes: Set<StoreRefreshScope> = [.ledgerVisible, .pomodoro]
            if includingTasks {
                scopes.insert(.tasks)
            }
            let plan = StoreRefreshPlan(scopes: scopes)
            try StoreRefreshCoordinator.refreshReadModels(self, plan: plan)
            if plan.validateSelection {
                validateSelectedTask()
            }
        } catch {
            logReadModelRefreshFailure(error)
        }
    }

    private func finishCommittedMutation(
        events: Set<StoreDomainEvent>
    ) {
        var postCommitError: Error?
        let plan = PerformanceSignpost.interval("Store refresh planning") {
            StoreRefreshPlanner.plan(after: events)
        }
        do {
            try StoreRefreshCoordinator.refresh(
                self,
                plan: plan
            )
        } catch {
            postCommitError = error
        }
        StoreMutationBroadcaster.publish(
            events: events,
            source: self
        )
        enqueueCommittedMutationSystemProjections(
            events: events
        )

        if let postCommitError {
            logReadModelRefreshFailure(postCommitError)
        }
    }

    func enqueueCommittedMutationSystemProjections(
        events: Set<StoreDomainEvent>
    ) {
        let scheduler: CommittedMutationSystemProjectionScheduler
        if let committedMutationSystemProjectionScheduler {
            scheduler = committedMutationSystemProjectionScheduler
        } else {
            guard writeAuthorization.usesApplicationState, let modelContext else { return }
            scheduler = CommittedMutationSystemProjectionSchedulerRegistry.shared
                .scheduler(for: modelContext.container)
        }
        scheduler.enqueue(
            events: events
        )
    }
}
