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

struct SmallWidgetContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.widgetContentMargins) private var contentMargins
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        smallBody
            .padding(contentMargins)
    }

    @ViewBuilder
    private var smallBody: some View {
        if let timer = snapshot.activeTimers.current {
            ActiveTimerContent(
                timer: timer,
                count: snapshot.activeTimers.count
            )
        } else if let previous = snapshot.previousTimer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TaskGlyph(iconName: previous.iconName, colorHex: previous.colorHex)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                Text(String.localizedStringWithFormat(
                    localized("widget.action.continueFormat"),
                    previous.title
                ))
                .font(.headline)
                .lineLimit(2)
                .privacySensitive()

                WidgetStartButton(taskID: previous.taskID) {
                    Label(localized("widget.action.continue"), systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: previous.colorHex) ?? .accentColor)
                .buttonBorderShape(.capsule)
                .frame(minHeight: 44)
                .accessibilityLabel(
                    Text(String.localizedStringWithFormat(
                        localized("widget.action.continueFormat"),
                        previous.title
                    ))
                )
            }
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

                if let task = snapshot.suggestedTasks(at: date).first {
                    WidgetStartButton(taskID: task.taskID) {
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TaskGlyph(iconName: timer.iconName, colorHex: timer.colorHex)
                Spacer(minLength: 0)
                WidgetStopCircleButton(segmentID: timer.id)
            }

            Text(timer.title)
                .font(.headline)
                .lineLimit(2)
                .privacySensitive()

            elapsedText
                .font(.system(.title2, design: .rounded).monospacedDigit())
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityLabel(Text(localized("widget.elapsed.label")))
                .accessibilityValue(elapsedText)

            if count > 1 {
                Text(String.localizedStringWithFormat(localized("widget.active.more"), count - 1))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if !dynamicTypeSize.isAccessibilitySize, !timer.path.isEmpty {
                Text(timer.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
        }
    }

    private var elapsedText: Text {
        Text(elapsedSince: timer.startedAt, until: timer.endsAt)
    }
}
