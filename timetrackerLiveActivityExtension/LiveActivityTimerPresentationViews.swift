import Foundation
import SwiftUI

/// Shared stopwatch `Text` used by the lock-screen row, the Dynamic Island row
/// and both compact regions so they can never disagree about the elapsed value.
func liveActivityStopwatchText(_ timer: LiveActivityTimer) -> Text {
    liveActivityStopwatchText(startedAt: timer.startedAt, endsAt: timer.endsAt)
}

func liveActivityStopwatchText(startedAt: Date, endsAt: Date?) -> Text {
    if endsAt != nil {
        return Text(elapsedSince: startedAt, until: endsAt)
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
