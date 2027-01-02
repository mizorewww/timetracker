import Foundation

extension TimeTrackerStore {
    private static let syncRefreshCoalescingDelay: Duration = .milliseconds(350)

    /// Persistent history narrows the catch-up to the models that changed;
    /// a window with no new transactions (an export or setup event) refreshes
    /// nothing.
    private func remoteChangeRefreshPlan() -> StoreRefreshPlan {
        guard let modelContext else {
            return StoreRefreshPlanner.plan(after: [.fullSync])
        }
        return remoteChangeHistory.refreshPlanSinceLastCatchUp(in: modelContext)
    }

    /// Catches the read models up on what widgets, Shortcuts, the Watch and
    /// CloudKit committed since the last catch-up.
    func refreshChangesSinceLastCatchUp() {
        let plan = remoteChangeRefreshPlan()
        guard plan.scopes.isEmpty == false else { return }
        do {
            try refresh(plan: plan)
        } catch {
            logUnpresentedFailure("Refresh", error)
        }
    }

    /// Coalesces CloudKit and remote-store notifications into one read-model
    /// catch-up per window; the window's most important event becomes the
    /// reported Cloud activity. A plain store change has none.
    func scheduleQuietRefresh(after activity: SyncActivityOutcome?) {
        if let activity, activity.priority >= pendingSyncActivity?.priority ?? 0 {
            pendingSyncActivity = activity
        }
        guard scheduledSyncRefreshTask == nil else { return }
        scheduledSyncRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.syncRefreshCoalescingDelay)
            } catch {
                return
            }
            guard let self else { return }
            scheduledSyncRefreshTask = nil
            var activity = pendingSyncActivity
            pendingSyncActivity = nil
            let plan = remoteChangeRefreshPlan()
            if plan.scopes.isEmpty == false {
                let running = Set(activeSegments.map(\.id))
                do {
                    try refresh(plan: plan)
                    if Set(activeSegments.map(\.id)) != running { onOutsideTimerChange?() }
                } catch {
                    activity = SyncActivityOutcome(
                        kind: activity?.kind ?? .remoteRefresh,
                        completedAt: Date(),
                        result: .failed(message: error.localizedDescription)
                    )
                }
                enqueueCommittedMutationSystemProjections(
                    events: [.fullSync]
                )
            }
            if let activity { lastSyncActivity = activity }
        }
    }
}

private extension SyncActivityOutcome {
    /// Failures outrank successes, and an import outranks an export or setup.
    var priority: Int {
        guard result == .succeeded else { return 3 }
        return kind == .importData ? 2 : 1
    }
}
