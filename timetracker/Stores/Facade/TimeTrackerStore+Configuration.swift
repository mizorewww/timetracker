import Foundation
import SwiftData

extension TimeTrackerStore {
    /// Runs once per scene. Throws the first startup step failure, after every
    /// step has run, so that the scene can present it.
    func configureIfNeeded(context: ModelContext) throws {
        guard writeAuthorization.writeSafety == .ready, taskRepository == nil else { return }
        configureRepositoriesIfNeeded(context: context)
        if writeAuthorization.usesApplicationState {
            installSyncObservers()
        }

        var startupErrors: [Error] = []
        #if DEBUG
        do {
            try context.performAtomicMutation(author: .bootstrapMaintenance) {
                try SeedData.replaceWithDemoData(context: context)
            }
        } catch {
            startupErrors.append(error)
        }
        #endif

        do {
            try refresh()
        } catch {
            startupErrors.append(error)
        }
        reconcileActivePomodoro()
        // `.fullSync` republishes every system surface, including the Watch
        // state a terminal Watch command outcome may not have recorded.
        enqueueCommittedMutationSystemProjections(events: [.fullSync])
        if writeAuthorization.usesApplicationState, AppCloudSync.checksCloudAccountAutomatically {
            Task {
                await refreshCloudAccountStatus()
            }
        }
        if let firstError = startupErrors.first {
            throw firstError
        }
    }

    /// Attaches persistence repositories without running application-startup
    /// seeding, observers, recovery, or background automations.
    /// Tests and narrowly scoped recovery flows can use this without claiming
    /// that the full application lifecycle has completed.
    func configureRepositoriesIfNeeded(context: ModelContext) {
        guard taskRepository == nil else { return }
        modelContext = context
        let taskRepository = SwiftDataTaskRepository(context: context)
        let timeRepository = SwiftDataTimeTrackingRepository(context: context)
        self.taskRepository = taskRepository
        self.timeRepository = timeRepository
        pomodoroRepository = SwiftDataPomodoroRepository(
            context: context,
            timeRepository: timeRepository
        )
    }
}
