import Foundation

nonisolated enum StoreRefreshScope: Hashable, CaseIterable, Sendable {
    case tasks
    case ledgerVisible
    case ledgerHistory
    case pomodoro
    case preferences
    case countdown
    case checklist
    case inbox
    case rollups
    case analytics

    static let full: Set<StoreRefreshScope> = Set(allCases)
}

nonisolated struct StoreInvalidationRange: Hashable, Sendable {
    let start: Date
    let end: Date

    init(start: Date, end: Date) {
        // Foundation traps when DateInterval is initialized with a reversed
        // range. Normalize here because invalidations may also describe legacy
        // or remotely imported records that predate current editor validation.
        self.start = min(start, end)
        self.end = max(start, end)
    }

    var dateInterval: DateInterval {
        DateInterval(start: start, end: end)
    }
}

nonisolated enum StoreDomainEvent: Hashable, Sendable {
    case tasksChanged
    case checklistChanged
    case ledgerChanged(taskID: UUID?, dateInterval: StoreInvalidationRange?, isVisible: Bool)
    case pomodoroChanged(taskID: UUID?)
    case preferenceChanged(key: String?)
    case countdownChanged
    case inboxChanged
    case remoteImportCompleted
    case fullSync

    fileprivate var scopes: Set<StoreRefreshScope> {
        switch self {
        case .tasksChanged: [.tasks, .rollups, .analytics]
        case .checklistChanged: [.checklist, .rollups, .analytics]
        case .ledgerChanged(_, _, isVisible: true), .pomodoroChanged: [.ledgerVisible, .pomodoro, .rollups, .analytics]
        case .ledgerChanged(_, _, isVisible: false): [.ledgerHistory, .rollups, .analytics]
        case .preferenceChanged: [.preferences]
        case .countdownChanged: [.countdown]
        case .inboxChanged: [.inbox]
        case .remoteImportCompleted, .fullSync: StoreRefreshScope.full
        }
    }

    /// The task a changed record belongs to.
    var recordTaskID: UUID? {
        switch self {
        case let .ledgerChanged(taskID, _, _), let .pomodoroChanged(taskID): taskID
        default: nil
        }
    }
}

/// What to read again after a change. Only the ledger is read in part: its
/// history is the one table that grows without end.
nonisolated struct StoreRefreshPlan: Equatable, Sendable {
    let scopes: Set<StoreRefreshScope>
    var affectedLedgerRanges: [StoreInvalidationRange] = []

    var refreshTasks: Bool {
        scopes.contains(.tasks)
    }

    var includeLedgerHistory: Bool {
        scopes.contains(.ledgerHistory)
    }

    var refreshLedger: Bool {
        scopes.contains(.ledgerVisible) || includeLedgerHistory
    }

    var refreshPomodoro: Bool {
        scopes.contains(.pomodoro)
    }

    var refreshPreferences: Bool {
        scopes.contains(.preferences)
    }

    var refreshCountdown: Bool {
        scopes.contains(.countdown)
    }

    var refreshChecklist: Bool {
        scopes.contains(.checklist)
    }

    var refreshInbox: Bool {
        scopes.contains(.inbox)
    }

    var refreshRollups: Bool {
        scopes.contains(.rollups) || refreshTasks || refreshLedger || refreshChecklist
    }

    var refreshAnalytics: Bool {
        scopes.contains(.analytics) || refreshTasks || refreshLedger || refreshChecklist
    }

    var validateSelection: Bool {
        refreshTasks || refreshLedger
    }
}

nonisolated enum StoreRefreshPlanner: Sendable {
    static func plan(after events: Set<StoreDomainEvent>) -> StoreRefreshPlan {
        StoreRefreshPlan(
            scopes: events.reduce(into: []) { $0.formUnion($1.scopes) },
            affectedLedgerRanges: events.compactMap {
                guard case let .ledgerChanged(_, range, _) = $0 else { return nil }
                return range
            }
        )
    }
}
