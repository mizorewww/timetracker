import Foundation
import Observation

/// The AI requests of one kind: at most three run at once, one per item.
@MainActor
@Observable
final class LLMSuggestionRequestLifecycle<Request, Failure> {
    private var runningByItemID: [UUID: (id: UUID, request: Request, task: Task<Void, Never>)] = [:]
    var failureByItemID: [UUID: Failure] = [:]
    /// Items the user asked about while no slot was free.
    @ObservationIgnored var pendingIDs: [UUID] = []

    var inFlightIDs: Set<UUID> {
        Set(runningByItemID.keys)
    }

    var hasFreeSlot: Bool {
        runningByItemID.count < 3
    }

    /// `next` runs once the slot is free again.
    func start<Success>(
        _ request: Request,
        for itemID: UUID,
        perform: @escaping () async throws -> Success,
        completion: @escaping (Result<Success, Error>) -> Void,
        next: @escaping () -> Void
    ) {
        let id = UUID()
        let task = Task { [weak self] in
            let result: Result<Success, Error>
            do {
                result = try await .success(perform())
            } catch {
                result = .failure(error)
            }
            // Cancelled, and maybe another one runs for the item by now.
            guard self?.runningByItemID[itemID]?.id == id else { return }
            completion(result)
            if self?.runningByItemID[itemID]?.id == id {
                self?.runningByItemID[itemID] = nil
            }
            next()
        }
        runningByItemID[itemID] = (id, request, task)
    }

    func cancel(where shouldCancel: (UUID, Request) -> Bool) {
        for (itemID, running) in runningByItemID where shouldCancel(itemID, running.request) {
            runningByItemID[itemID] = nil
            running.task.cancel()
        }
    }
}
