import Foundation
import SwiftUI

/// Shared stopwatch `Text` used by the lock-screen row, the Dynamic Island row
/// and both compact regions so they can never disagree about the elapsed value.
func liveActivityStopwatchText(_ timer: LiveActivityTimer) -> Text {
    if timer.endsAt != nil {
        return Text(elapsedSince: timer.startedAt, until: timer.endsAt)
    }
    return Text(
        .currentDate,
        format: .stopwatch(
            startingAt: timer.startedAt,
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
            // A time with an end fills the width it gets.
            .multilineTextAlignment(.trailing)
            .frame(
                minWidth: style == .lockScreen ? 78 : 64,
                idealWidth: style == .lockScreen ? 88 : 72,
                maxWidth: style == .lockScreen ? 104 : 84,
                minHeight: 44,
                alignment: .trailing
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "live.timer.elapsed"))
            .accessibilityValue(stopwatchText)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier(
                style == .lockScreen
                    ? "liveActivity.lockScreen.timer"
                    : "liveActivity.expanded.timer"
            )
    }

    private var stopwatchText: Text {
        liveActivityStopwatchText(timer)
    }
}
