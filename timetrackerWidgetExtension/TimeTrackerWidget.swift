import AppIntents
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
        let now = Date()
        completion(context.isPreview ? placeholder(in: context) : ActiveTimerEntry(date: now, snapshot: SharedWidgetSnapshotStore().load()))
    }

    /// Generates entries for when the rows close up and for the 24h suggestion schedule; the
    /// app reloads timelines whenever a store mutation commits.
    func getTimeline(in _: Context, completion: @escaping (Timeline<ActiveTimerEntry>) -> Void) {
        let now = Date()
        guard let snapshot = SharedWidgetSnapshotStore().load() else {
            completion(Timeline(entries: [ActiveTimerEntry(date: now, snapshot: nil)], policy: .never))
            return
        }
        var dates = [now]
        dates += Set(snapshot.suggestions.map(\.from) + [snapshot.settlesAt].compactMap(\.self)).filter { $0 > now }.sorted()
        let entries = dates.map { ActiveTimerEntry(date: $0, snapshot: snapshot) }
        completion(Timeline(entries: entries, policy: .never))
    }

    private static func previewSnapshot(now: Date = Date()) -> WidgetSnapshot {
        let taskID = UUID(uuidString: "510DF5D1-2F55-41E6-A0D5-6E5B6BD13A5A")!
        let sample = WidgetRecentTaskSnapshot(
            taskID: taskID,
            title: localized("widget.preview.task"),
            path: localized("widget.preview.path"),
            colorHex: "3478F6",
            iconName: "hammer.fill"
        )
        return WidgetSnapshot(
            generatedAt: now,
            activeTimers: [
                WidgetTimerSnapshot(
                    id: UUID(uuidString: "E13DC2F2-4F2B-46A0-8FF0-7BA77252B86B")!,
                    taskID: taskID,
                    title: localized("widget.preview.task"),
                    path: localized("widget.preview.path"),
                    startedAt: now.addingTimeInterval(-15 * 60),
                    colorHex: "3478F6",
                    iconName: "hammer.fill"
                ),
            ],
            recentTasks: [sample],
            suggestions: [SystemSurfaceSuggestionSlot(from: now, taskIDs: [taskID])],
            previousTimer: sample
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
        .contentMarginsDisabled()
    }
}

struct InboxCaptureControlWidget: ControlWidget {
    static let kind = "me.mezorewww.timetracker.control.inboxCapture"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: OpenInboxCaptureIntent()) {
                Label(localized("widget.control.inboxCapture"), systemImage: "tray.and.arrow.down")
            }
        }
        .displayName(LocalizedStringResource("widget.control.inboxCapture"))
        .description(LocalizedStringResource("widget.control.inboxCapture.description"))
    }
}

@main
struct TimeTrackerWidgetBundle: WidgetBundle {
    var body: some Widget {
        TimeTrackerActiveTimerWidget()
        InboxCaptureControlWidget()
    }
}
