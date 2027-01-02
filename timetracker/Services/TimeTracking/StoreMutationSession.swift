import Foundation
import SwiftData

/// The one store mutation boundary. Every durable write authorizes, takes the
/// store lock, and runs in a context created only after the lock is held, so it
/// never acts on a stale snapshot. Only the app process opens the store; the
/// widget, Live Activity and Watch app never do.
nonisolated struct StoreMutationSession: Sendable {
    /// Exports and tt read off the main actor, so main-actor isolation alone does
    /// not keep them apart from a write. Recursive because a command may run
    /// another one.
    private static let lock = NSRecursiveLock()

    let container: ModelContainer

    /// The rows that each save changes, while someone wants to know: what undo takes back can be done again.
    @MainActor private static var writes: [[CommandLineCommit.RowChange]]?

    @MainActor
    static func recordingWrites<Result>(_ body: () -> Result) -> (result: Result, writes: [[CommandLineCommit.RowChange]]) {
        writes = []
        defer { writes = nil }
        let result = body()
        return (result, (writes ?? []).filter { !$0.isEmpty })
    }

    /// Runs the operation in a fresh context committed
    /// with one atomic save.
    @MainActor
    func withFreshMutationContext<Result>(
        author: TimeTrackerHistoryAuthor = .localMutation,
        _ operation: (ModelContext) throws -> Result
    ) throws -> Result {
        try withLockedFreshContext { context in
            try context.performAtomicMutation(author: author) {
                let result = try operation(context)
                if Self.writes != nil { try Self.writes?.append(CommandLineRows.changes(in: context, of: container)) }
                return result
            }
        }
    }

    /// Holds the store lock around a fresh context without
    /// saving, for consistent reads and for callers off the main actor that
    /// authorize and save themselves.
    func withLockedFreshContext<Result>(
        _ operation: (ModelContext) throws -> Result
    ) rethrows -> Result {
        try Self.lock.withLock {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            return try operation(context)
        }
    }
}
