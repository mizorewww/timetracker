import Foundation

enum TaskRepositoryError: LocalizedError, Equatable {
    case invalidMove
    case categoryUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidMove:
            AppStrings.localized("task.error.invalidMove")
        case .categoryUnavailable:
            AppStrings.localized("taskCategory.error.unavailable")
        }
    }
}

/// The record that its task cannot take.
struct RecordTaskError: LocalizedError {
    let segmentID: UUID
    /// The task that was named for it.
    let taskID: UUID
    let reason: TimeTrackingRepositoryError

    var errorDescription: String? {
        reason.errorDescription
    }
}

/// Why a task cannot receive time.
enum TaskTrackingObstacle: String {
    case archived = "task.archived.trackingUnavailable"
    case completed = "task.completed.trackingUnavailable"
    case deleted = "task.deleted.trackingUnavailable"
    case focusNeedsTask = "segment.error.focusNeedsTask"
    case noTaskOnDay = "task.recurrence.day.trackingUnavailable"
    case skippedDay = "task.recurrence.skipped.trackingUnavailable"
    case futureDay = "task.recurrence.future.trackingUnavailable"

    /// What to say where it is no failure but the state of that day.
    var dayTitle: String? {
        switch self {
        case .skippedDay: AppStrings.localized("task.recurrence.skipped.title")
        case .futureDay: AppStrings.localized("task.recurrence.future.title")
        case .archived, .completed, .deleted, .focusNeedsTask, .noTaskOnDay: nil
        }
    }
}

enum TimeTrackingRepositoryError: LocalizedError, Equatable {
    case invalidTimeRange
    case futureTime
    case taskUnavailable(TaskTrackingObstacle)
    case closedSegmentCannotReopen

    var errorDescription: String? {
        switch self {
        case .invalidTimeRange:
            AppStrings.localized("time.endAfterStart")
        case .futureTime:
            AppStrings.localized("segment.error.timeNotFuture")
        case let .taskUnavailable(obstacle):
            AppStrings.localized(obstacle.rawValue)
        case .closedSegmentCannotReopen:
            AppStrings.localized("segment.error.cannotReopen")
        }
    }

    /// The title of the message where it is no failure.
    var failureReason: String? {
        if case let .taskUnavailable(obstacle) = self { obstacle.dayTitle } else { nil }
    }
}
