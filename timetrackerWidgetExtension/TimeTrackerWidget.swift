import Foundation
import SwiftUI
import WidgetKit

struct ActiveTimerEntry: TimelineEntry {
    let date: Date
    /// Nil until the app has written one that this version can read.
    let snapshot: WidgetSnapshot?
}

struct ActiveTimerProvider: TimelineProvider {
    func placeholder(in _: Context) -> ActiveTimerEntry {
        ActiveTimerEntry(date: Date(), snapshot: Self.previewSnapshot())
    }

    func getSnapshot(in context: Context, completion: @escaping (ActiveTimerEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entry())
    }

    /// The app reloads the widget whenever it writes a snapshot.
    func getTimeline(in _: Context, completion: @escaping (Timeline<ActiveTimerEntry>) -> Void) {
        completion(Timeline(entries: [entry()], policy: .never))
    }

    private func entry() -> ActiveTimerEntry {
        ActiveTimerEntry(date: Date(), snapshot: SharedWidgetSnapshotStore().load())
    }

    private static func previewSnapshot(now: Date = Date()) -> WidgetSnapshot {
        WidgetSnapshot(
            generatedAt: now,
            activeTimers: [
                WidgetTimerSnapshot(
                    id: UUID(uuidString: "E13DC2F2-4F2B-46A0-8FF0-7BA77252B86B")!,
                    taskID: UUID(uuidString: "510DF5D1-2F55-41E6-A0D5-6E5B6BD13A5A")!,
                    title: localized("widget.preview.task"),
                    path: localized("widget.preview.path"),
                    startedAt: now.addingTimeInterval(-15 * 60),
                    colorHex: "3478F6",
                    iconName: "hammer.fill"
                ),
            ],
            recentTasks: []
        )
    }
}

struct TimeTrackerActiveTimerWidget: Widget {
    let kind = SharedWidgetSnapshotStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ActiveTimerProvider()) { entry in
            ActiveTimerWidgetView(entry: entry)
        }
        .configurationDisplayName(localized("widget.active.displayName"))
        .description(localized("widget.active.description"))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct TimeTrackerWidgetBundle: WidgetBundle {
    var body: some Widget {
        TimeTrackerActiveTimerWidget()
    }
}
