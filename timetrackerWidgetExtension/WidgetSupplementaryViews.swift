import AppIntents
import SwiftUI

struct MediumWidgetContent: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let snapshot: WidgetSnapshot
    let date: Date

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            SmallWidgetContent(snapshot: snapshot, date: date)
        } else {
            // The timers and the suggestions each have a side, so neither moves the other.
            HStack(spacing: 10) {
                WidgetTimerRows(snapshot: snapshot, date: date)
                suggestions
            }
            .padding(10)
        }
    }

    private var suggestions: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                tile(0)
                inboxButton
            }
            ForEach(1 ..< WidgetSnapshot.tileCount, id: \.self) { tile($0) }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func tile(_ index: Int) -> some View {
        let tile = snapshot.tile(index, at: date)
        if let tile, tile.isReady, tile.isRunning == false {
            WidgetStartButton(taskID: tile.task.taskID) { label(tile, hasIcon: index > 0) }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text(String.localizedStringWithFormat(localized("widget.action.startTaskFormat"), tile.task.title))
                )
        } else if let tile {
            InertButton { label(tile, hasIcon: index > 0).opacity(tile.isRunning ? 1 : 0.5) }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The first tile shares its row with the Inbox button and has no room for an icon.
    private func label(_ tile: WidgetSnapshot.Tile, hasIcon: Bool) -> some View {
        HStack(spacing: 6) {
            WidgetTaskBar(colorHex: tile.isRunning ? "8E8E93" : tile.task.colorHex)

            if hasIcon {
                Image(systemName: TaskSymbolDefaults.resolvedIconName(tile.task.iconName))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tile.isRunning ? .secondary : Color(hex: tile.task.colorHex) ?? .accentColor)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(tile.task.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tile.isRunning ? .secondary : .primary)
                    .lineLimit(tile.isRunning ? 1 : 2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                if tile.isRunning {
                    Text(localized("widget.tile.running"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }

    private var inboxButton: some View {
        Button(intent: OpenInboxCaptureIntent()) {
            Image(systemName: "tray.and.arrow.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(Color.accentColor.opacity(0.16), in: Circle())
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(localized("widget.control.inboxCapture")))
    }
}

/// The running timers in their rows, see `TimerPlaces`, and in the free ones what can be
/// started. Nothing but the Stop of its own row is ever at the trailing edge of a row. Below
/// them, as on the Lock Screen, is Undo and how many more run.
struct WidgetTimerRows: View {
    private static let stopWidth: CGFloat = 44
    let snapshot: WidgetSnapshot
    let date: Date
    /// Offered when nothing runs.
    var suggestions: [WidgetSnapshot.Tile] = []

    private enum Place {
        case timer(WidgetTimerSnapshot)
        case previous(WidgetRecentTaskSnapshot)
        case suggestion(WidgetSnapshot.Tile)
        case nothingRuns
        case free
    }

    var body: some View {
        let places = places
        VStack(spacing: 6) {
            ForEach(places.indices, id: \.self) { index in
                Group {
                    if index == TimerPlaces.count, hidden > 0 || undo != nil {
                        footer
                    } else {
                        view(for: places[index], settledBy: index < TimerPlaces.count ? date : date.addingTimeInterval(-TimerPlaces.hold))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    private var isIdle: Bool {
        snapshot.activeTimers.running.isEmpty
    }

    private var undo: TimerUndo? {
        snapshot.undo(at: date)
    }

    private var hidden: Int {
        snapshot.activeTimers.running.count - snapshot.timerRows(at: date).compactMap(\.self).running.count
    }

    /// The rows and, last, the place below them.
    private var places: [Place] {
        let rows = snapshot.timerRows(at: date)
        var places = (0 ... TimerPlaces.count).map { index in
            (rows.indices.contains(index) ? rows[index] : nil).map(Place.timer) ?? .free
        }
        func freeRows() -> [Int] {
            places.indices.filter { if case .free = places[$0] { true } else { false } }
        }
        if let previous = snapshot.previousTimer(at: date) {
            // Best in the row that it had.
            let free = freeRows().dropLast()
            let own = free.first { snapshot.activeTimers.indices.contains($0) && snapshot.activeTimers[$0].taskID == previous.taskID }
            if let place = own ?? free.first { places[place] = .previous(previous) }
        }
        if isIdle {
            for (place, tile) in zip(freeRows(), suggestions) { places[place] = .suggestion(tile) }
            if freeRows().count == places.count { places[0] = .nothingRuns }
        }
        return places
    }

    @ViewBuilder
    private func view(for place: Place, settledBy date: Date) -> some View {
        switch place {
        case let .timer(timer):
            if isIdle, let last = snapshot.previousTimer, last.taskID == timer.taskID {
                HStack(spacing: 0) {
                    startButton(last, title: TimersText.resume(last.title))
                    stopColumn(timer)
                }
            } else {
                row(timer)
            }
        case let .previous(task):
            startRow(task, title: TimersText.resume(task.title))
        case let .suggestion(tile):
            // Not before the rows are settled: until then another, or Undo, may be drawn there.
            if tile.isReady, snapshot.isSettled(at: date) {
                startRow(tile.task, title: tile.task.title)
            } else {
                InertButton { startLabel(tile.task, title: tile.task.title).opacity(0.5) }
            }
        case .nothingRuns:
            Label(localized("widget.empty.title"), systemImage: "timer")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        case .free:
            InertButton { Color.clear.contentShape(Rectangle()) }
        }
    }

    private func startRow(_ task: WidgetRecentTaskSnapshot, title: String) -> some View {
        HStack(spacing: 0) {
            startButton(task, title: title)
            InertButton { Color.clear.frame(width: Self.stopWidth).contentShape(Rectangle()) }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let undo {
                Button(intent: LiveActivityUndoTimerIntent(undo: undo)) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                        Text(TimersText.undo(undo))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .privacySensitive()
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if hidden > 0 {
                Text(TimersText.more(hidden))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .minimumScaleFactor(0.8)
                    .frame(width: undo == nil ? nil : Self.stopWidth)
            }
        }
        // Larger text has no room for both.
        .dynamicTypeSize(...(undo != nil && hidden > 0 ? DynamicTypeSize.large : .accessibility5))
    }

    private func row(_ timer: WidgetTimerSnapshot) -> some View {
        HStack(spacing: 6) {
            WidgetTaskBar(colorHex: timer.colorHex)
            VStack(alignment: .leading, spacing: 1) {
                Text(timer.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(timer.stoppedAt == nil ? .primary : .secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .privacySensitive()
                elapsed(timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            stopColumn(timer)
        }
    }

    @ViewBuilder
    private func stopColumn(_ timer: WidgetTimerSnapshot) -> some View {
        if timer.stoppedAt != nil {
            InertButton {
                Text(TimersText.stopped)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: Self.stopWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
        } else if timer.stopHeldUntil != nil {
            InertButton { stopIcon.opacity(0.35) }
        } else {
            Button(intent: WidgetStopTimerIntent(segmentID: timer.id.uuidString)) { stopIcon }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(localized("widget.action.stop")))
        }
    }

    private var stopIcon: some View {
        Image(systemName: "stop.fill")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .frame(width: 38, height: 38)
            .background(Color.red, in: Circle())
            .frame(width: Self.stopWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    private func elapsed(_ timer: WidgetTimerSnapshot) -> Text {
        if let stoppedAt = timer.stoppedAt {
            Text(ElapsedClockFormatter.padded(Int(stoppedAt.timeIntervalSince(timer.startedAt))))
        } else {
            Text(elapsedSince: timer.startedAt, until: timer.endsAt)
        }
    }

    private func startButton(_ task: WidgetRecentTaskSnapshot, title: String) -> some View {
        WidgetStartButton(taskID: task.taskID) { startLabel(task, title: title) }
            .buttonStyle(.plain)
    }

    private func startLabel(_ task: WidgetRecentTaskSnapshot, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill")
                .foregroundStyle(Color(hex: task.colorHex) ?? .accentColor)
            Text(title)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .privacySensitive()
        }
        .font(.caption.weight(.semibold))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct WidgetTaskBar: View {
    let colorHex: String?

    var body: some View {
        Capsule()
            .fill(Color(hex: colorHex) ?? .accentColor)
            .frame(width: 3.5)
            .padding(.vertical, 6)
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
