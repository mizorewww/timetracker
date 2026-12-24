import UIKit

/// Timing display, Live Activity status, the Today heatmap and countdown
/// events.
final class GeneralSettingsViewController: SettingsPageViewController {
    /// Names being typed; they are saved when editing ends.
    private var titleDrafts: [UUID: String] = [:]

    override func makeSections() -> [ListSection] {
        var sections = [timingSection]
        #if !targetEnvironment(macCatalyst)
        sections.append(liveActivitySection)
        #endif
        return sections + [heatmapSection] + countdownSections
    }

    private var timingSection: ListSection {
        let store = store
        let title = SettingsCategory.general.title
        return ListSection(
            id: "timing",
            header: AppStrings.localized("settings.displayTiming"),
            footer: AppStrings.localized("settings.displayTiming.footer"),
            rows: [
                .toggle(
                    id: "parallelTimers",
                    title: AppStrings.localized("settings.allowParallelTimers"),
                    isOn: store.preferences.allowParallelTimers
                ) { [weak self] value in
                    self?.perform(title) { try store.setAllowParallelTimers(value) }
                }
                .icon("timer.circle", .systemOrange),
                .toggle(
                    id: "grossAndWall",
                    title: AppStrings.localized("settings.showWallGross"),
                    isOn: store.preferences.showGrossAndWallTogether
                ) { [weak self] value in
                    self?.perform(title) { try store.setShowGrossAndWallTogether(value) }
                }
                .icon("rectangle.split.2x1", .systemTeal),
            ]
        )
    }

    // MARK: - Live Activity

    #if !targetEnvironment(macCatalyst)
    private var liveActivitySection: ListSection {
        let coordinator = LiveActivityCoordinator.shared
        let (key, symbol, tint): (String, String, UIColor) = switch coordinator.status {
        case .ready: ("ready", "livephoto", .systemBlue)
        case .active: ("active", "checkmark", .systemGreen)
        case .denied: ("denied", "livephoto.slash", .systemOrange)
        case .removed: ("removed", "xmark", .systemOrange)
        case .failed: ("system", "exclamationmark.triangle", .systemRed)
        }
        var rows = [
            ListRow.text(
                id: "liveActivity.status",
                title: AppStrings.localized("liveActivity.settings.status.\(key).title"),
                subtitle: AppStrings.localized("liveActivity.settings.status.\(key).message"),
                identifier: "settings.liveActivity.status"
            )
            .icon(symbol, tint),
        ]
        switch coordinator.status {
        case .denied:
            rows.append(.button(
                id: "liveActivity.openSystemSettings",
                title: AppStrings.localized("liveActivity.settings.openSystemSettings"),
                identifier: "settings.liveActivity.openSystemSettings"
            ) {
                UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!)
            })
        case .removed, .failed:
            rows.append(.button(
                id: "liveActivity.retry",
                title: AppStrings.localized("liveActivity.settings.retry"),
                identifier: "settings.liveActivity.retry",
                action: coordinator.retry
            ))
        case .ready, .active:
            break
        }
        return ListSection(
            id: "liveActivity",
            header: AppStrings.localized("liveActivity.settings.title"),
            footer: AppStrings.localized("liveActivity.settings.footer"),
            rows: rows
        )
    }
    #endif

    // MARK: - Heatmap

    private var heatmapSection: ListSection {
        let store = store
        let title = AppStrings.localized("heatmap.settings.title")
        let selectedCount = store.todayHeatmapSelectedTaskIDs.count
        return ListSection(
            id: "heatmap",
            header: title,
            footer: AppStrings.localized("heatmap.settings.footer"),
            rows: [
                .picker(
                    id: "heatmap.period",
                    title: AppStrings.localized("heatmap.settings.period"),
                    options: ActivityHeatmapPeriod.allCases.map {
                        ($0, AppStrings.localized("heatmap.settings.period.\($0.rawValue)"))
                    },
                    selection: store.preferences.todayHeatmapPeriod,
                    identifier: "settings.todayHeatmap.period"
                ) { [weak self] period in
                    self?.perform(title) { try store.setTodayHeatmapPeriod(period) }
                }
                .icon("calendar", .systemGreen),
                .text(
                    id: "heatmap.tasks",
                    title: AppStrings.localized("heatmap.settings.tasks"),
                    value: selectedCount == 0
                        ? AppStrings.localized("heatmap.settings.off")
                        : String.localizedStringWithFormat(
                            AppStrings.localized("heatmap.settings.taskCount"),
                            selectedCount
                        ),
                    showsDisclosure: true,
                    identifier: "settings.todayHeatmap.tasks"
                ) { [weak self] in
                    guard let self else { return }
                    navigationController?.pushViewController(
                        TaskPickerViewController.todayHeatmap(context: context),
                        animated: true
                    )
                }
                .icon("square.grid.3x3.fill", .systemGreen),
            ]
        )
    }

    // MARK: - Countdown events

    private var countdownSections: [ListSection] {
        let add = ListSection(
            id: "countdown",
            header: AppStrings.localized("settings.countdown"),
            footer: AppStrings.localized("settings.countdown.footer"),
            rows: [
                .button(
                    id: "countdown.add",
                    title: AppStrings.localized("settings.countdown.add")
                ) { [weak self] in
                    self?.addEvent()
                }
                .icon("calendar.badge.plus", .tintColor),
            ]
        )
        return [add] + store.countdownEvents.map(section(for:))
    }

    private func section(for event: CountdownEvent) -> ListSection {
        let id = event.id.uuidString
        let nameLabel = AppStrings.localized("settings.countdown.eventName")
        let title = titleDrafts[event.id] ?? event.title

        var rows = [
            ListRow.textField(
                id: "\(id).title",
                text: title,
                placeholder: nameLabel,
                identifier: "settings.countdown.title.field",
                configure: { $0.autocapitalizationType = .sentences },
                onChange: { [weak self] text in
                    self?.titleDrafts[event.id] = text
                    self?.reload()
                },
                onEndEditing: { [weak self] in
                    guard let self else { return }
                    if saveTitle(of: event) { titleDrafts[event.id] = nil }
                    reload()
                }
            )
            .icon("pencil", .systemBlue),
        ]
        if UserText.singleLine(title).isEmpty {
            rows.append(.message(
                id: "\(id).error",
                text: MissingNameError.countdownEvent.localizedDescription,
                identifier: "settings.countdown.title.error"
            ))
        }
        rows.append(.date(
            id: "\(id).date",
            title: AppStrings.localized("settings.countdown.date"),
            date: event.date,
            mode: .date
        ) { [weak self] date in
            guard let self else { return }
            perform(AppStrings.localized("settings.countdown")) {
                try self.store.updateCountdownEvent(event, date: date)
            }
        }
        .icon("calendar", .systemGreen))
        rows.append(.button(
            id: "\(id).delete",
            title: AppStrings.delete,
            isDestructive: true
        ) { [weak self] in
            self?.confirmDeletion(of: event)
        }
        .icon("trash", .systemRed))
        return ListSection(id: id, rows: rows)
    }

    private func addEvent() {
        let known = Set(store.countdownEvents.map(\.id))
        perform(AppStrings.localized("settings.countdown")) { try store.addCountdownEvent() }
        guard let added = store.countdownEvents.first(where: { known.contains($0.id) == false }) else { return }
        beginEditing(row: "\(added.id.uuidString).title")
    }

    override func saveDrafts() {
        // The field keeps what was typed, a space at the end included.
        for event in store.countdownEvents { _ = saveTitle(of: event) }
    }

    /// False while the typed name is empty or could not be saved.
    private func saveTitle(of event: CountdownEvent) -> Bool {
        guard let draft = titleDrafts[event.id] else { return true }
        guard let title = try? UserText.name(draft, of: .countdownEvent) else { return false }
        return title == event.title
            || context.feedbackRouter.perform(title: AppStrings.localized("settings.countdown")) {
                try store.updateCountdownEvent(event, title: title)
            } != nil
    }

    private func confirmDeletion(of event: CountdownEvent) {
        view.endEditing(true)
        confirm(
            title: String(format: AppStrings.localized("common.deleteNamedFormat"), event.title),
            message: AppStrings.localized("settings.countdown.delete.confirm.message"),
            actionTitle: AppStrings.delete
        ) { [weak self] in
            guard let self else { return }
            perform(AppStrings.localized("settings.countdown")) {
                try self.store.deleteCountdownEvent(event)
            }
        }
    }
}
