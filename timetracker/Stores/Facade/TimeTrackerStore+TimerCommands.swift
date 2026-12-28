import Foundation
import SwiftData

extension TimeTrackerStore {
    @discardableResult
    func startTask(_ task: TaskNode, alongside: Bool = false) throws -> Bool {
        let didStart = try startTask(taskID: task.id, alongside: alongside)
        if didStart {
            selectTask(task.id, revealInToday: false)
        }
        return didStart
    }

    @discardableResult
    func startTask(
        taskID: UUID,
        source: TimeSessionSource = .timer,
        movesToToday: Bool = false,
        alongside: Bool = false
    ) throws -> Bool {
        try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0)
                .start(taskID: taskID, source: source, movesToToday: movesToToday, alongside: alongside)
        }.segmentID != nil
    }

    var timerPickerMode: TimerPickerMode {
        activeSegments.isEmpty ? .start : .switchTimer
    }

    @discardableResult
    func goBack(source: TimeSessionSource = .timer) throws -> UUID? {
        try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0).goBack(source: source)
        }.segmentID
    }

    @discardableResult
    func stop(segment: TimeSegment) throws -> Bool {
        try stopTimer(segmentID: segment.id)
    }

    @discardableResult
    func stopTimer(
        segmentID: UUID? = nil,
        taskID: UUID? = nil
    ) throws -> Bool {
        try performLedgerCommand {
            try StoreScopedTimerCommandCoordinator(session: $0).stop(segmentID: segmentID, taskID: taskID)
        }.segmentID != nil
    }
}
