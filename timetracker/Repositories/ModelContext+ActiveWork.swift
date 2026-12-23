import Foundation
import SwiftData

nonisolated extension ModelContext {
    /// Tasks with a running timer or an unfinished Pomodoro.
    func taskIDsWithActiveWork() throws -> Set<UUID> {
        let timeRepository = SwiftDataTimeTrackingRepository(context: self)
        let pomodoroRepository = SwiftDataPomodoroRepository(context: self, timeRepository: timeRepository)
        return try Set(timeRepository.activeSegments().map(\.taskID))
            .union(pomodoroRepository.activeRuns().map(\.taskID))
    }
}
