import Foundation

/// What the Live Activity shows of the running timer.
nonisolated struct LiveActivityTimer: Codable, Hashable, Sendable {
    var taskTitle: String
    var taskPath: String
    var taskPathAbbreviated: String
    var iconName: String
    var colorHex: String
    var startedAt: Date
}

#if !targetEnvironment(macCatalyst)
import ActivityKit

nonisolated struct TimeTrackingActivityAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveActivityTimer

    var segmentID: String
}
#endif
