import Foundation
import SwiftUI

/// Shared stopwatch `Text` used by the lock-screen row, the Dynamic Island row
/// and both compact regions so they can never disagree about the elapsed value.
func liveActivityStopwatchText(startedAt: Date) -> Text {
    Text(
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

    let startedAt: Date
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
        liveActivityStopwatchText(startedAt: startedAt)
    }
}
