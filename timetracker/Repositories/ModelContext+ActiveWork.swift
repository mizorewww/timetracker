import Foundation
import SwiftData

nonisolated extension ModelContext {
    /// Tasks with a running timer or an unfinished Pomodoro.
    func taskIDsWithActiveWork() throws -> Set<UUID> {
        let timeRepository = SwiftDataTimeTrackingRepository(context: self)
        let pomodoroRepository = SwiftDataPomodoroRepository(context: self, timeRepository: timeRepository)
        // A timer whose record was deleted or moved elsewhere is shown nowhere.
        let shownSegments = try timeRepository.activeSegments()
            .filter { try timeRepository.recordedTaskID(of: $0) == $0.taskID }
        return try Set(shownSegments.map(\.taskID)).union(pomodoroRepository.activeRuns().map(\.taskID))
    }
}
