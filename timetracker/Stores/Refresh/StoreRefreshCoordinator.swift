import Foundation

@MainActor
enum StoreRefreshCoordinator {
    static func refresh(_ store: TimeTrackerStore, plan: StoreRefreshPlan) throws {
        guard store.taskRepository != nil, store.timeRepository != nil else { return }

        try PerformanceSignpost.interval("Store refresh") {
            try refreshPrimaryDomains(
                on: store,
                plan: plan,
                schedulesPomodoroReconciliation: true
            )
            refreshDerivedDomains(on: store, plan: plan)
            applyScenePostRefreshEffects(on: store, plan: plan)
        }
    }

    static func refreshReadModels(_ store: TimeTrackerStore, plan: StoreRefreshPlan) throws {
        guard store.taskRepository != nil, store.timeRepository != nil else { return }
        try PerformanceSignpost.interval("Store recovery read-model refresh") {
            try refreshPrimaryDomains(
                on: store,
                plan: plan,
                schedulesPomodoroReconciliation: false
            )
            refreshDerivedDomains(on: store, plan: plan)
        }
    }

    private static func refreshPrimaryDomains(
        on store: TimeTrackerStore,
        plan: StoreRefreshPlan,
        schedulesPomodoroReconciliation: Bool
    ) throws {
        do {
            if plan.refreshTasks {
                try PerformanceSignpost.interval("Task domain refresh") {
                    try store.refreshTaskDomain(plan: plan)
                }
            }
            if plan.refreshLedger {
                try PerformanceSignpost.interval("Ledger domain refresh") {
                    try store.refreshLedgerDomain(plan: plan)
                }
            }
            if plan.refreshPomodoro {
                try PerformanceSignpost.interval("Pomodoro domain refresh") {
                    try store.refreshPomodoroDomain(
                        schedulesReconciliation: schedulesPomodoroReconciliation
                    )
                }
            }
            if plan.refreshPreferences {
                try PerformanceSignpost.interval("Preference domain refresh") {
                    try store.refreshPreferenceDomain()
                }
            }
            if plan.refreshCountdown {
                try PerformanceSignpost.interval("Countdown fetch") {
                    let events = try store.fetchCountdownEvents()
                    // An edited event is still the same object, and assigning an
                    // equal array tells no page about it.
                    store.withMutation(keyPath: \.countdownEvents) { store.countdownEvents = events }
                }
            }
            if plan.refreshChecklist {
                try PerformanceSignpost.interval("Checklist fetch") {
                    try store.refreshChecklistDomain(plan: plan)
                }
            }
            if plan.refreshInbox {
                try PerformanceSignpost.interval("Inbox fetch") {
                    try store.refreshInboxDomain(plan: plan)
                }
            }
        } catch {
            // History catch-up never replays what a failed refresh missed.
            store.needsFullRefresh = true
            throw error
        }
    }

    private static func refreshDerivedDomains(on store: TimeTrackerStore, plan: StoreRefreshPlan) {
        if plan.refreshRollups {
            PerformanceSignpost.interval("Rollup refresh") {
                store.refreshRollupDomain(plan: plan)
            }
        }
        if plan.refreshAnalytics {
            PerformanceSignpost.interval("Analytics cache refresh") {
                store.refreshAnalyticsDomain()
            }
        }
    }

    private static func applyScenePostRefreshEffects(
        on store: TimeTrackerStore,
        plan: StoreRefreshPlan
    ) {
        if plan.validateSelection {
            store.validateSelectedTask()
        }

        if plan.refreshInbox || plan.refreshTasks || plan.refreshPreferences {
            store.autoSuggestInboxItemsIfNeeded()
        }

        if plan.refreshChecklist || plan.refreshTasks || plan.refreshPreferences {
            store.autoSuggestChecklistVisualsIfNeeded()
        }
    }
}
