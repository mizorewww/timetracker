import AppIntents
import SwiftUI

struct MediumWidgetContent: View {
    private static let stopWidth: CGFloat = 48
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            SmallWidgetContent(snapshot: snapshot, date: date)
        } else {
            regularContent
        }
    }

    private var regularContent: some View {
        let suggested = Array(snapshot.suggestedTasks(at: date).prefix(WidgetSnapshot.tileCount))
        return VStack(spacing: 6) {
            topRow

            if suggested.isEmpty {
                Link(destination: SystemSurfaceDeepLinks.today) {
                    Label(localized("widget.action.open"), systemImage: "arrow.up.forward.app")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
            } else {
                suggestionGrid(suggested)
            }
        }
        // Tighter outer margins give the two candidate rows taller tap targets.
        .padding(10)
    }

    private var topRow: some View {
        HStack(spacing: 0) {
            if let timer = snapshot.activeTimers.current {
                HStack(spacing: 8) {
                    TaskGlyph(iconName: timer.iconName, colorHex: timer.colorHex)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(timer.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .privacySensitive()
                        HStack(spacing: 4) {
                            Text(elapsedSince: timer.startedAt, until: timer.endsAt)
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                            if snapshot.activeTimers.count > 1 {
                                Text(String.localizedStringWithFormat(
                                    localized("widget.active.more"),
                                    snapshot.activeTimers.count - 1
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

                Button(intent: WidgetTimerIntents.stop(segmentID: timer.id)) {
                    Image(systemName: "stop.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.red, in: Circle())
                        .frame(minWidth: Self.stopWidth, minHeight: 44)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(localized("widget.action.stop")))
            } else if let previous = snapshot.previousTimer {
                WidgetStartButton(taskID: previous.taskID) {
                    HStack(spacing: 8) {
                        Image(systemName: "play.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color(hex: previous.colorHex) ?? .accentColor)
                        Text(String.localizedStringWithFormat(
                            localized("widget.action.continueFormat"),
                            previous.title
                        ))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .privacySensitive()
                        Spacer(minLength: 0)
                    }
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The system may still draw the widget from before the last tap. A tap on the
                // Stop it shows then must not start anything.
                .padding(.trailing, Self.stopWidth)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "timer")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(localized("widget.empty.title"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }

            Button(intent: OpenInboxCaptureIntent()) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38)
                    .background(Color.accentColor.opacity(0.16), in: Circle())
                    .frame(minWidth: 48, minHeight: 44)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(localized("widget.control.inboxCapture")))
        }
        .frame(height: 44)
    }

    private func suggestionGrid(_ tasks: [WidgetRecentTaskSnapshot]) -> some View {
        let topPair = Array(tasks.prefix(2))
        let bottomPair = Array(tasks.dropFirst(2).prefix(2))
        return VStack(spacing: 5) {
            suggestionRow(topPair)
            if bottomPair.isEmpty == false {
                suggestionRow(bottomPair)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func suggestionRow(_ rowTasks: [WidgetRecentTaskSnapshot]) -> some View {
        HStack(spacing: 6) {
            ForEach(rowTasks) { task in
                WidgetStartButton(taskID: task.taskID) {
                    HStack(spacing: 6) {
                        Capsule()
                            .fill(Color(hex: task.colorHex) ?? .accentColor)
                            .frame(width: 3.5)
                            .padding(.vertical, 6)

                        Image(systemName: TaskSymbolDefaults.resolvedIconName(task.iconName))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
                            .accessibilityHidden(true)

                        Text(task.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 28, maxHeight: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text(String.localizedStringWithFormat(
                        localized("widget.action.startTaskFormat"),
                        task.title
                    ))
                )
            }
            if rowTasks.count == 1 {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown until the app has written its data.
struct WidgetUnavailableContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.title2)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(localized("widget.unavailable.title"))
                .font(.headline)
                .lineLimit(2)
            Text(localized("widget.unavailable.message"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Label(localized("widget.action.open"), systemImage: "arrow.up.forward.app")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct TaskGlyph: View {
    let iconName: String?
    let colorHex: String?

    var body: some View {
        Image(systemName: TaskSymbolDefaults.resolvedIconName(iconName))
            .font(.title3.weight(.medium))
            .foregroundStyle(color)
            .frame(minWidth: 24)
            .accessibilityHidden(true)
    }

    private var color: Color {
        Color(hex: colorHex) ?? .blue
    }
}
