import ActivityKit
import SwiftUI
import WidgetKit

struct ExpandedActivityDetails: View {
    let context: ActivityViewContext<TimeTrackingActivityAttributes>

    var body: some View {
        LiveActivityTimerRow(
            state: context.state,
            style: .expanded
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
