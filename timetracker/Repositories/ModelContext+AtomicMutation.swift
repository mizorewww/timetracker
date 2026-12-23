import Foundation
import SwiftData

nonisolated enum TimeTrackerHistoryAuthor: Sendable {
    case localMutation
    case bootstrapMaintenance

    /// Store mutations carry this process's identity so the remote-change
    /// catch-up can skip commits whose scenes already refreshed in-process
    /// (`StoreMutationBroadcaster`), while widget, Shortcuts, Watch, and
    /// CloudKit transactions still refresh.
    private static let processInstanceID = UUID().uuidString

    var transactionAuthor: String {
        switch self {
        case .localMutation:
            "me.mezorewww.timetracker.local-mutation.v1.\(Self.processInstanceID)"
        case .bootstrapMaintenance:
            "me.mezorewww.timetracker.bootstrap-maintenance.v1"
        }
    }
}

nonisolated extension ModelContext {
    /// Commits everything `action` changes with one save, attributed to
    /// `historyAuthor`. A failure rolls all of it back. Repositories only
    /// change the context; this is the one place that saves.
    func performAtomicMutation<Result>(
        author historyAuthor: TimeTrackerHistoryAuthor,
        _ action: () throws -> Result
    ) throws -> Result {
        let previousAuthor = author
        author = historyAuthor.transactionAuthor
        defer { author = previousAuthor }
        do {
            let result = try action()
            try save()
            return result
        } catch {
            rollback()
            throw error
        }
    }
}
