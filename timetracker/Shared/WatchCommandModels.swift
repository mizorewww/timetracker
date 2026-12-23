import Foundation

nonisolated struct WatchTimerCommand: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var type: WatchTimerCommandType
    var taskID: UUID?
    var segmentID: UUID?
    var issuedAt: Date
    var deviceID: String
}

nonisolated extension WatchTimerCommand {
    func targetsSameAction(as other: WatchTimerCommand) -> Bool {
        type == other.type && taskID == other.taskID && segmentID == other.segmentID
    }

    func isRecent(at now: Date) -> Bool {
        let age = now.timeIntervalSince(issuedAt)
        return age >= -SystemSurfaceLimits.maximumFutureClockSkew && age <= WatchTransportLimits.maximumCommandAge
    }
}

nonisolated enum WatchTimerCommandType: String, Codable, Equatable, Sendable {
    case startTask
    case stopSegment
}

/// A terminal acknowledgement for one command submitted by Apple Watch.
///
/// Start and stop are idempotent on the iPhone (an already-running task keeps
/// its segment; a stopped segment stays stopped), so a retry is always safe.
nonisolated struct WatchCommandResult: Codable, Equatable, Identifiable, Sendable {
    var commandID: UUID
    var status: WatchCommandResultStatus
    var completedAt: Date = .init()
    var relatedID: UUID?

    var id: UUID {
        commandID
    }

    var completesWithoutUserAction: Bool {
        status == .success
    }
}

nonisolated enum WatchCommandResultStatus: String, Codable, Equatable, Sendable {
    case success
    case missingTask
    case missingSegment
    case invalid
    case failed
    case timeout
}

nonisolated struct WatchFailedCommand: Equatable, Identifiable, Sendable {
    var command: WatchTimerCommand
    var result: WatchCommandResult

    var id: UUID {
        command.id
    }
}

/// In-memory command lifecycle for the watch UI: a command is pending until
/// the iPhone answers or it times out, then retryable from the failed list.
nonisolated struct WatchCommandQueueState: Equatable, Sendable {
    private(set) var pendingCommands: [WatchTimerCommand] = []
    private(set) var failedCommands: [WatchFailedCommand] = []

    /// Refuses a second tap while the same action is waiting or failed.
    @discardableResult
    mutating func enqueue(_ command: WatchTimerCommand) -> Bool {
        let isRepeated = (pendingCommands + failedCommands.map(\.command)).contains {
            $0.id != command.id && $0.targetsSameAction(as: command)
        }
        guard isRepeated == false else { return false }
        pendingCommands.removeAll { $0.id == command.id }
        failedCommands.removeAll { $0.id == command.id }
        pendingCommands.append(command)
        return true
    }

    @discardableResult
    mutating func resolve(_ result: WatchCommandResult) -> WatchTimerCommand? {
        let command = pendingCommands.first { $0.id == result.commandID }
            ?? failedCommands.first { $0.id == result.commandID }?.command
        guard let command else { return nil }

        pendingCommands.removeAll { $0.id == result.commandID }
        failedCommands.removeAll { $0.id == result.commandID }
        if !result.completesWithoutUserAction {
            failedCommands.append(WatchFailedCommand(command: command, result: result))
        }
        return command
    }

    @discardableResult
    mutating func timeOut(
        commandID: UUID,
        completedAt: Date = Date()
    ) -> WatchCommandResult? {
        guard pendingCommands.contains(where: { $0.id == commandID }) else { return nil }
        let result = WatchCommandResult(
            commandID: commandID,
            status: .timeout,
            completedAt: completedAt,
            relatedID: nil
        )
        resolve(result)
        return result
    }

    @discardableResult
    mutating func retry(
        commandID: UUID,
        issuedAt: Date = Date()
    ) -> WatchTimerCommand? {
        guard var command = failedCommands.first(where: { $0.id == commandID })?.command else {
            return nil
        }
        command.issuedAt = issuedAt
        guard enqueue(command) else { return nil }
        return command
    }

    mutating func discard(commandID: UUID) {
        failedCommands.removeAll { $0.id == commandID }
    }
}
