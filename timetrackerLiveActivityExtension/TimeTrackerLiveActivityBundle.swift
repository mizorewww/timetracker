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
                // All in one region: those beside the camera leave a name half the width.
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 0) {
                        // Once the second is there it stays, so that nothing below it moves.
                        ForEach(0 ..< max(1, context.state.board?.slots.count ?? 0), id: \.self) { index in
                            // The camera reaches into the first.
                            TimerSlotView(slot: context.slot(index), isSmall: true, titleInset: index == 0 ? 12 : 0)
                                .frame(height: StopIcon.size)
                        }
                        LiveActivityFooter(context: context)
                    }
                    // The system allows 160 points.
                    .padding(.top, -13)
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
