import AppIntents
import Foundation
import SwiftUI
import WidgetKit

struct ActiveTimerWidgetView: View {
    @Environment(\.widgetFamily) private var family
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
            case .systemMedium: MediumWidgetContent(snapshot: snapshot)
            default: SmallWidgetContent(snapshot: snapshot)
            }
        } else {
            WidgetUnavailableContent()
        }
    }
}

struct SmallWidgetContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot

    var body: some View {
        if let timer = snapshot.activeTimers.first {
            ActiveTimerContent(
                timer: timer,
                count: snapshot.activeTimers.count
            )
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "timer")
                    .font(.title2)
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)

                Text(localized("widget.empty.title"))
                    .font(.headline)
                    .lineLimit(2)

                if !dynamicTypeSize.isAccessibilitySize {
                    Text(localized("widget.empty.message"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if let task = snapshot.recentTasks.first {
                    Button(intent: OpenWidgetLinkIntent(link: WidgetDeepLinks.startTimer(taskID: task.taskID))) {
                        Label(task.title, systemImage: "play.fill")
                            .font(.caption.weight(.semibold))
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                            .privacySensitive()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        Text(String.localizedStringWithFormat(
                            localized("widget.action.startTaskFormat"),
                            task.title
                        ))
                    )
                } else {
                    Label(localized("widget.action.open"), systemImage: "arrow.up.forward.app")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
            }
        }
    }
}

struct ActiveTimerContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let timer: WidgetTimerSnapshot
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TaskGlyph(iconName: timer.iconName, colorHex: timer.colorHex)
                Text(timer.title)
                    .font(.headline)
                    .lineLimit(2)
                    .privacySensitive()
                Spacer(minLength: 0)
                Button(intent: OpenWidgetLinkIntent(link: WidgetDeepLinks.stopTimer(segmentID: timer.id))) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption.weight(.bold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(localized("widget.action.openToStop")))
            }

            elapsedText
                .font(.system(.title2, design: .rounded).monospacedDigit())
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityLabel(Text(localized("widget.elapsed.label")))
                .accessibilityValue(elapsedText)

            if !dynamicTypeSize.isAccessibilitySize, !timer.path.isEmpty {
                Text(timer.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }

            if count > 1 {
                Text(String.localizedStringWithFormat(localized("widget.active.more"), count - 1))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var elapsedText: Text {
        Text(elapsedSince: timer.startedAt, until: timer.endsAt)
    }
}
