import Foundation
import SwiftUI

/// Shared stopwatch `Text` used by the lock-screen row, the Dynamic Island row
/// and both compact regions so they can never disagree about the elapsed value.
func liveActivityStopwatchText(_ timer: LiveActivityTimer) -> Text {
    liveActivityStopwatchText(startedAt: timer.startedAt, endsAt: timer.endsAt, stoppedAt: timer.stoppedAt)
}

func liveActivityStopwatchText(startedAt: Date, endsAt: Date?, stoppedAt: Date?) -> Text {
    if let stoppedAt {
        return Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(startedAt))))
    }
    if let endsAt, startedAt < endsAt {
        return Text(focusFrom: startedAt, to: endsAt, at: Date())
    }
    return Text(
        .currentDate,
        format: .stopwatch(
            startingAt: startedAt,
            showsHours: true,
            maxFieldCount: 3,
            maxPrecision: .seconds(1)
        )
    )
}
