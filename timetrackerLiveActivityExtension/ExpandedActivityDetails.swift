import ActivityKit
import SwiftUI
import WidgetKit

struct ExpandedActivityDetails: View {
    let context: ActivityViewContext<TimeTrackingActivityAttributes>

    var body: some View {
        VStack(spacing: 8) {
            LiveActivityTimerRow(
                state: context.state,
                style: .expanded
            )
            LiveActivityActionButtons(state: context.state, isStale: context.isStale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
