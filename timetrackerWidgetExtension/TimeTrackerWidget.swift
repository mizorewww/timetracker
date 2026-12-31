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
        // The system has the new picture of the one that was tapped, but shows it only as it goes on to
        // a later entry, also where that looks the same.
        let redraws = stride(from: 0, to: WidgetFrame.hold, by: 2).map { now.addingTimeInterval($0) }
        let entries = Set(redraws + snapshot.changeDates.filter { $0 > now }).sorted().map {
            ActiveTimerEntry(date: $0, snapshot: snapshot)
        }
        completion(Timeline(entries: entries, policy: .never))
    }

    private static func previewSnapshot(now: Date = Date()) -> WidgetSnapshot {
        let next = WidgetRecentTaskSnapshot(
            taskID: UUID(uuidString: "510DF5D1-2F55-41E6-A0D5-6E5B6BD13A5A")!,
            title: localized("widget.preview.nextTask"),
            path: "",
            colorHex: "34C759",
            iconName: "book.fill"
        )
        let timer = WidgetTimerSnapshot(
            id: UUID(uuidString: "E13DC2F2-4F2B-46A0-8FF0-7BA77252B86B")!,
            taskID: UUID(uuidString: "2C1C1D55-0B1B-4D43-9A63-5B4B3F1E8A10")!,
            title: localized("widget.preview.task"),
            path: localized("widget.preview.path"),
            startedAt: now.addingTimeInterval(-15 * 60),
            colorHex: "3478F6",
            iconName: "hammer.fill"
        )
        return WidgetSnapshot(
            generatedAt: now,
            activeTimers: [timer],
            recentTasks: [next],
            frames: [WidgetFrame(from: .distantPast, rows: [TimerSlot(timer: timer), nil], taskIDs: [next.taskID])]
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
