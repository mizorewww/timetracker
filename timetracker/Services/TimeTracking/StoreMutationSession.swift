import Foundation
import SwiftData

/// The one store mutation boundary. Every durable write authorizes, takes the
/// store lock, and runs in a context created only after the lock is held, so it
/// never acts on a stale snapshot. Only the app process opens the store; the
/// widget, Live Activity and Watch app never do.
nonisolated struct StoreMutationSession: Sendable {
    /// AI workspace changes are applied off the main actor, so main-actor
    /// isolation alone does not serialize writers. Recursive because a command
    /// may run another one.
    private static let lock = NSRecursiveLock()

    let container: ModelContainer
    var writeAuthorization: StoreWriteAuthorization = .applicationState

    /// Authorizes the write and runs the operation in a fresh context committed
    /// with one atomic save.
    @MainActor
    func withFreshMutationContext<Result>(
        author: TimeTrackerHistoryAuthor = .localMutation,
        _ operation: (ModelContext) throws -> Result
    ) throws -> Result {
        try writeAuthorization.requireUserWritesAllowed()
        return try withLockedFreshContext { context in
            try context.performAtomicMutation(author: author) {
                try operation(context)
            }
        }
    }

    /// Holds the store lock around a fresh context without authorizing or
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
