import AppIntents
import Foundation
import SwiftUI
import WidgetKit

struct ActiveTimerWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var contentMargins
    let entry: ActiveTimerEntry

    var body: some View {
        content
            .containerBackground(.fill.tertiary, for: .widget)
            .widgetURL(SystemSurfaceDeepLinks.today)
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = entry.snapshot {
            switch family {
            case .systemMedium:
                MediumWidgetContent(snapshot: snapshot, date: entry.date)
            default:
                SmallWidgetContent(snapshot: snapshot, date: entry.date)
            }
        } else {
            WidgetUnavailableContent()
                .padding(contentMargins)
        }
    }
}
