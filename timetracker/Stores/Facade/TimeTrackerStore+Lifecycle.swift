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
        case invalidTimeRange
        case taskCategoryNameRequired
        case taskTrackingUnavailable
        case llmConfigurationIncomplete

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                "TimeTrackerStore has not been configured with a ModelContext."
            case .taskSelectionRequired:
                Self.localized("task.selectRequired")
            case .invalidTimeRange:
                Self.localized("time.endAfterStart")
            case .taskCategoryNameRequired:
                Self.localized("taskCategory.nameRequired")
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

    /// Runs a command and refreshes this scene from what it changed. `onError`
    /// brings the scene up to date when the command was refused because it
    /// showed something outdated.
    @discardableResult
    func performStoreCommand<Outcome>(
        eventsForOutcome: (Outcome) -> Set<StoreDomainEvent>,
        onError: ((Error) -> Void)? = nil,
        command: (StoreMutationSession) throws -> Outcome
    ) throws -> Outcome {
        do {
            let outcome = try command(requireMutationSession())
            finishStoreScopedMutation(events: eventsForOutcome(outcome))
            return outcome
        } catch {
            onError?(error)
            throw error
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

    /// Brings this scene, the other scenes and the widget, Watch and Live
    /// Activity up to date with a write that has committed. A command that
    /// changed nothing has no events.
    func finishStoreScopedMutation(events: Set<StoreDomainEvent>) {
        guard events.isEmpty == false else { return }
        refreshLoggingFailure(plan: StoreRefreshPlanner.plan(after: events))
        StoreMutationBroadcaster.publish(events: events, source: self)
        enqueueCommittedMutationSystemProjections(events: events)
    }

    func enqueueCommittedMutationSystemProjections(
        events: Set<StoreDomainEvent>
    ) {
        guard writeAuthorization.usesApplicationState else { return }
        CommittedMutationSystemProjectionScheduler.shared.enqueue(events: events)
    }
}
