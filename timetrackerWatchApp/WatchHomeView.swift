import SwiftUI

struct WatchBoundaryEditTarget: Identifiable, Equatable {
    let segmentID: UUID
    let taskID: UUID
    let edge: SegmentBoundaryEdge

    var id: String {
        "\(segmentID.uuidString)-\(edge.rawValue)"
    }
}

enum WatchTimeFormatting {
    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func range(from start: Date, to end: Date) -> String {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: start, to: max(start, end))
    }
}

struct WatchHomeView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    let store: WatchAppStore

    @State private var editingTarget: WatchBoundaryEditTarget?
    @State private var undoReferenceDate = Date()

    private var snapshot: WatchStateSnapshot {
        store.snapshot
    }

    private var activeTaskIDs: Set<UUID> {
        Set(snapshot.activeTimers.map(\.taskID))
    }

    private var hasActiveTimers: Bool {
        snapshot.activeTimers.isEmpty == false
    }

    private var suggestionTasks: [WatchRecentTaskSnapshot] {
        let taskByID = Dictionary(
            snapshot.recentTasks.map { ($0.taskID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return store.frozenSuggestionTaskIDs.compactMap { taskByID[$0] }
    }

    var body: some View {
        NavigationStack {
            List {
                if let edit = store.lastBoundaryEdit {
                    Section {
                        Button(action: store.undoLastBoundaryEdit) {
                            WatchBoundaryUndoBanner(date: edit.newDate)
                        }
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.green.opacity(0.2))
                        )
                    }
                }

                if hasActiveTimers {
                    activeTimersContent
                } else {
                    idleContent
                }

                if suggestionTasks.isEmpty == false {
                    Section("watch.suggestions.title") {
                        ForEach(suggestionTasks) { task in
                            WatchTaskActionRow(
                                task: task,
                                isRunning: activeTaskIDs.contains(task.taskID),
                                hasActiveTimers: hasActiveTimers,
                                showPath: false,
                                onSwitch: {
                                    guard activeTaskIDs.contains(task.taskID) == false else { return }
                                    store.startTask(task.taskID, alongside: false)
                                },
                                onRunAlongside: {
                                    store.startTask(task.taskID, alongside: true)
                                }
                            )
                        }
                    }
                }

                Section {
                    if activeTaskIDs.contains(UnassignedTask.id) == false {
                        Button {
                            store.startTask(nil, alongside: false)
                        } label: {
                            Label("watch.action.trackNow", systemImage: "plus.circle")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                    }

                    TextFieldLink(prompt: Text("watch.inbox.prompt")) {
                        Label("watch.action.addInbox", systemImage: "tray.and.arrow.down")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    } onSubmit: { text in
                        store.addInboxItem(text: text)
                    }

                    NavigationLink {
                        WatchAllTasksView(store: store)
                    } label: {
                        Label("watch.tasks.all", systemImage: "list.bullet")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }

                if store.pendingCommands.isEmpty == false, store.isReachable == false {
                    Section {
                        Text(String.localizedStringWithFormat(
                            String(localized: "watch.offline.pendingFormat"),
                            store.pendingCommands.count
                        ))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listSectionSpacing(.compact)
            .task(id: undoTaskKey) {
                undoReferenceDate = Date()
                guard let latest = snapshot.activeTimers.current,
                      snapshot.canUndoStart(of: latest, now: undoReferenceDate)
                else { return }
                let remaining = latest.startedAt
                    .addingTimeInterval(TimerGoBackPolicy.undoWindow + 0.1)
                    .timeIntervalSinceNow
                guard remaining > 0 else { return }
                try? await Task.sleep(for: .seconds(remaining))
                undoReferenceDate = Date()
            }
            .sheet(item: $editingTarget) { target in
                WatchBoundaryEditorView(
                    snapshot: snapshot,
                    target: target,
                    onSave: { originalDate, newDate in
                        store.moveBoundary(
                            segmentID: target.segmentID,
                            taskID: target.taskID,
                            edge: target.edge,
                            originalDate: originalDate,
                            to: newDate
                        )
                    }
                )
            }
        }
    }

    @ViewBuilder
    private var activeTimersContent: some View {
        let timers = snapshot.activeTimers
        let isMultiple = timers.count > 1

        ForEach(timers) { timer in
            Section {
                WatchActiveTimerHeaderRow(timer: timer, isCompact: isMultiple) {
                    editingTarget = WatchBoundaryEditTarget(segmentID: timer.id, taskID: timer.taskID, edge: .start)
                }

                Button(role: .destructive) {
                    store.stopTimer(segmentID: timer.id, taskID: timer.taskID)
                } label: {
                    Text("watch.action.stop")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .listRowBackground(Capsule().fill(Color.red))
            }
        }

        if let latest = snapshot.activeTimers.current {
            undoOrBackSection(latestActive: latest)
        }
    }

    private var undoTaskKey: String {
        guard let latest = snapshot.activeTimers.current else { return "none" }
        let latestEnded = snapshot.latestEndedSegment?.endedAt.timeIntervalSinceReferenceDate ?? 0
        return "\(latest.id.uuidString)-\(latest.startedAt.timeIntervalSinceReferenceDate)-\(latestEnded)"
    }

    @ViewBuilder
    private func undoOrBackSection(latestActive: WatchActiveTimerSnapshot) -> some View {
        if snapshot.canUndoStart(of: latestActive, now: max(undoReferenceDate, Date())) {
            Section {
                Button {
                    store.undoStart(segmentID: latestActive.id)
                } label: {
                    Label("watch.action.undo", systemImage: "arrow.uturn.backward")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        } else if let previous = snapshot.previousResumeCandidate {
            Section {
                Button {
                    let taskID = previous.taskID == UnassignedTask.id ? nil : previous.taskID
                    store.startTask(taskID, alongside: false)
                } label: {
                    Label {
                        Text(String.localizedStringWithFormat(
                            String(localized: "watch.action.backToFormat"),
                            previous.title
                        ))
                        .lineLimit(dynamicTypeSize >= .xxLarge ? 3 : 2)
                        .minimumScaleFactor(0.85)
                        .privacySensitive()
                        .redacted(reason: isLuminanceReduced ? .placeholder : [])
                    } icon: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private var idleContent: some View {
        if let lastEnded = snapshot.latestEndedSegment {
            Section {
                if lastEnded.isTrackable {
                    Button {
                        let taskID = lastEnded.taskID == UnassignedTask.id ? nil : lastEnded.taskID
                        store.startTask(taskID, alongside: false)
                    } label: {
                        HStack(spacing: 6) {
                            if dynamicTypeSize < .xxLarge {
                                Image(systemName: "play.fill")
                                    .font(.footnote.weight(.bold))
                                    .accessibilityHidden(true)
                            }
                            Text(String.localizedStringWithFormat(
                                String(localized: "watch.action.continueFormat"),
                                lastEnded.title
                            ))
                            .font(.headline)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .multilineTextAlignment(.center)
                            .privacySensitive()
                            .redacted(reason: isLuminanceReduced ? .placeholder : [])
                        }
                        .foregroundStyle(contrastForeground(for: lastEnded.colorHex))
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .listRowBackground(Capsule().fill(Color(hex: lastEnded.colorHex) ?? .accentColor))
                }

                Button {
                    editingTarget = WatchBoundaryEditTarget(segmentID: lastEnded.id, taskID: lastEnded.taskID, edge: .end)
                } label: {
                    WatchLastEndedRow(segment: lastEnded)
                }

                TextFieldLink(prompt: Text("watch.resumeNote.prompt")) {
                    WatchResumeNoteLabel(note: lastEnded.note)
                } onSubmit: { text in
                    store.setNote(segmentID: lastEnded.id, taskID: lastEnded.taskID, text: text)
                }
            }
        } else if store.hasReceivedSnapshot == false {
            Section {
                Text("watch.waiting.message")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .listRowBackground(Color.clear)
            }
        }
    }

    private func contrastForeground(for hex: String?) -> Color {
        guard let rgb = HexColorParser.components(for: hex) else { return .white }
        let luminance = 0.2126 * rgb.red + 0.7152 * rgb.green + 0.0722 * rgb.blue
        return luminance > 0.65 ? .black : .white
    }
}

private struct WatchActiveTimerHeaderRow: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    let timer: WatchActiveTimerSnapshot
    let isCompact: Bool
    let onTap: () -> Void

    private var accentColor: Color {
        Color(hex: timer.colorHex) ?? .accentColor
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: isCompact ? 3 : 5) {
                VStack(spacing: 3) {
                    Text(timer.title)
                        .font(.headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                        .privacySensitive()
                        .redacted(reason: isLuminanceReduced ? .placeholder : [])

                    Capsule()
                        .fill(accentColor)
                        .frame(width: 34, height: 3)
                        .accessibilityHidden(true)
                }

                Text(elapsedSince: timer.startedAt, until: timer.endsAt)
                    .font(.system(isCompact ? .title2 : .largeTitle, design: .rounded).weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, minHeight: isCompact ? 58 : 70)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        .accessibilityHint(Text("watch.timer.editStartHint"))
    }
}

private struct WatchBoundaryUndoBanner: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let date: Date

    private var changedText: String {
        String.localizedStringWithFormat(
            String(localized: "watch.boundary.changedFormat"),
            WatchTimeFormatting.clock(date)
        )
    }

    var body: some View {
        Group {
            if dynamicTypeSize >= .xxLarge {
                VStack(alignment: .leading, spacing: 2) {
                    Text(changedText)
                        .font(.footnote.monospacedDigit())
                    Text("watch.action.undo")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.green)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Text(changedText)
                            .font(.footnote.monospacedDigit())
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("watch.action.undo")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.green)
                            .lineLimit(1)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(changedText)
                            .font(.footnote.monospacedDigit())
                        Text("watch.action.undo")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

private struct WatchLastEndedRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    let segment: WatchEndedSegmentSnapshot

    private var rangeText: String {
        WatchTimeFormatting.range(from: segment.startedAt, to: segment.endedAt)
    }

    var body: some View {
        Group {
            if dynamicTypeSize >= .xxLarge {
                verticalContent
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        titleView
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        rangeView
                    }
                    verticalContent
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 2)
        .accessibilityHint(Text("watch.timer.editEndHint"))
    }

    private var verticalContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleView
                .lineLimit(2)
            rangeView
        }
    }

    private var titleView: some View {
        Text(segment.title)
            .font(.headline)
            .privacySensitive()
            .redacted(reason: isLuminanceReduced ? .placeholder : [])
    }

    private var rangeView: some View {
        Text(rangeText)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}

private struct WatchResumeNoteLabel: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    let note: String?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            if let note, note.isEmpty == false {
                Text(note)
                    .font(.footnote)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .privacySensitive()
                    .redacted(reason: isLuminanceReduced ? .placeholder : [])
            } else {
                Text("watch.resumeNote.title")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 2)
    }
}

struct WatchTaskActionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var suppressNextTap = false
    @State private var showsOptions = false

    let task: WatchRecentTaskSnapshot
    let isRunning: Bool
    let hasActiveTimers: Bool
    let showPath: Bool
    let onSwitch: () -> Void
    let onRunAlongside: () -> Void

    private var tint: Color {
        Color(hex: task.colorHex) ?? .blue
    }

    private var isStacked: Bool {
        dynamicTypeSize >= .xxLarge
    }

    var body: some View {
        Button {
            if suppressNextTap {
                suppressNextTap = false
                return
            }
            onSwitch()
        } label: {
            content
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    guard hasActiveTimers, isRunning == false else { return }
                    suppressNextTap = true
                    showsOptions = true
                }
        )
        .onChange(of: showsOptions) { _, presented in
            if presented == false {
                suppressNextTap = false
            }
        }
        .onDisappear {
            suppressNextTap = false
        }
        .confirmationDialog(
            task.title,
            isPresented: $showsOptions,
            titleVisibility: .visible
        ) {
            Button("watch.action.switch", action: onSwitch)
            Button("watch.action.runAlongside", action: onRunAlongside)
        }
        .accessibilityAction(named: Text("watch.action.runAlongside")) {
            if hasActiveTimers, isRunning == false {
                showsOptions = true
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isStacked {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    taskIcon
                    Spacer(minLength: 4)
                    trailingIcon
                }
                titleView
                if showPath, task.path.isEmpty == false {
                    pathView
                }
            }
        } else {
            HStack(spacing: 8) {
                taskIcon
                VStack(alignment: .leading, spacing: 2) {
                    titleView
                    if showPath, task.path.isEmpty == false {
                        pathView
                    }
                }
                Spacer(minLength: 2)
                trailingIcon
            }
        }
    }

    private var taskIcon: some View {
        Image(systemName: TaskSymbolDefaults.resolvedIconName(task.iconName))
            .font(.title3.weight(.medium))
            .foregroundStyle(tint)
            .frame(minWidth: 26)
            .accessibilityHidden(true)
    }

    private var titleView: some View {
        Text(task.title)
            .font(.headline)
            .lineLimit(isStacked ? 3 : 2)
            .multilineTextAlignment(.leading)
            .privacySensitive()
            .redacted(reason: isLuminanceReduced ? .placeholder : [])
    }

    private var pathView: some View {
        Text(task.path)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(isStacked ? 2 : 1)
            .privacySensitive()
            .redacted(reason: isLuminanceReduced ? .placeholder : [])
    }

    @ViewBuilder
    private var trailingIcon: some View {
        if isRunning {
            Image(systemName: "timer")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
                .accessibilityLabel(Text("watch.tasks.running"))
        }
    }
}
