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

struct TimerText: View {
    enum Style {
        case lockScreen
        case expanded

        var iconSize: CGFloat {
            self == .lockScreen ? 34 : 30
        }

        var showsPath: Bool {
            self == .lockScreen
        }
    }

    let timer: LiveActivityTimer
    let style: Style

    var body: some View {
        stopwatchText
            .font(
                style == .lockScreen
                    ? .title3.monospacedDigit().weight(.semibold)
                    : .headline.monospacedDigit().weight(.semibold)
            )
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "live.timer.elapsed"))
            .accessibilityValue(stopwatchText)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier(style == .lockScreen ? "liveActivity.lockScreen.timer" : "")
    }

    private var stopwatchText: Text {
        liveActivityStopwatchText(timer)
    }
}
