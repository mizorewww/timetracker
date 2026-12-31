import ActivityKit
import Foundation
import SwiftUI
import WidgetKit

@main
struct TimeTrackerLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        TimeTrackerLiveActivityWidget()
    }
}

struct TimeTrackerLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TimeTrackingActivityAttributes.self) { context in
            LockScreenTimerView(context: context)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(SystemSurfaceDeepLinks.today)
        } dynamicIsland: { context in
            let rows = context.state.shownRows(isStale: context.isStale)
            return DynamicIsland {
                // The first row is beside the camera: below it is only room for one more and the footer.
                DynamicIslandExpandedRegion(.leading) {
                    if let first = rows.first {
                        TimerRowTitle(row: first, isNarrow: true)
                            .frame(height: TimerRowStop.size)
                            .liveActivityTextSize()
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let first = rows.first {
                        TimerRowStop(row: first)
                            .liveActivityTextSize()
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 0) {
                        ForEach(rows.dropFirst()) { row in
                            HStack(spacing: 10) {
                                TimerRowTitle(row: row, isNarrow: true)
                                TimerRowStop(row: row)
                            }
                            .frame(height: TimerRowStop.size)
                        }
                        LiveActivityFooter(state: context.state, isStale: context.isStale)
                    }
                    // The space between the regions is height that the footer needs.
                    .padding(.top, -8)
                    .liveActivityTextSize()
                }
            } compactLeading: {
                Link(destination: SystemSurfaceDeepLinks.today) {
                    ActivityIconView(iconName: context.state.iconName, colorHex: context.state.colorHex, size: 22)
                }
                .accessibilityLabel(context.state.taskTitle)
            } compactTrailing: {
                CompactTimerSurface(
                    context: context,
                    maxWidth: 50,
                    minimumScaleFactor: 0.7
                )
                .accessibilityIdentifier("liveActivity.compact.timer")
            } minimal: {
                CompactTimerSurface(
                    context: context,
                    maxWidth: 45,
                    minimumScaleFactor: 0.55
                )
            }
            .contentMargins(.bottom, 8, for: .expanded)
            .keylineTint(Color(hex: context.state.colorHex) ?? .blue)
            .widgetURL(SystemSurfaceDeepLinks.today)
        }
        .supplementalActivityFamilies([.small])
    }
}

/// Compact/minimal Dynamic Island timer region: one stopwatch surface shared by
/// the trailing and minimal slots, differing only in width and scale.
struct CompactTimerSurface: View {
    let context: ActivityViewContext<TimeTrackingActivityAttributes>
    let maxWidth: CGFloat
    let minimumScaleFactor: CGFloat

    var body: some View {
        let timer = liveActivityStopwatchText(context.state)
        Link(destination: SystemSurfaceDeepLinks.today) {
            timer
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(minimumScaleFactor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: maxWidth)
                .accessibilityHidden(true)
        }
        .accessibilityLabel(String(localized: "live.timer.elapsed"))
        .accessibilityValue(timer)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
