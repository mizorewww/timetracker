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
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedActivityDetails(context: context)
                }
            } compactLeading: {
                Link(destination: SystemSurfaceDeepLinks.today) {
                    HStack(spacing: 3) {
                        ActivityIconView(state: context.state, size: 18)
                        Text(context.state.taskTitle)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()
                        if let count = context.state.otherRunningCount {
                            Text(verbatim: "+\(count)")
                                .font(.caption2.weight(.semibold))
                                .layoutPriority(1)
                        }
                    }
                    .frame(maxWidth: 62, alignment: .leading)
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
