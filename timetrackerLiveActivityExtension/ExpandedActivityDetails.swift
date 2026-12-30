import ActivityKit
import SwiftUI
import WidgetKit

struct ExpandedActivityDetails: View {
    let context: ActivityViewContext<TimeTrackingActivityAttributes>

    var body: some View {
        VStack(spacing: 8) {
            if context.state.others?.isEmpty == false {
                // The island has no room for more than the timers themselves.
                ParallelTimerRows(state: context.state, maximumCount: 2)
            } else {
                LiveActivityTimerRow(
                    state: context.state,
                    style: .expanded
                )
                LiveActivityActionButtons(state: context.state, isStale: context.isStale)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
