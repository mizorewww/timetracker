import UIKit

/// Timing display, Live Activity status, the Today heatmap and countdown
/// events.
final class GeneralSettingsViewController: SettingsPageViewController {
    private var titleDrafts: [UUID: CountdownTitleDraft] = [:]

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
            footer: AppStrings.localized("settings.displayTiming.systemAppearanceFooter"),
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
        let title = AppStrings.localized("settings.countdown")
        let events = store.countdownEvents
        let introduction = ListSection(
            id: "countdown",
            header: title,
            footer: AppStrings.localized("settings.countdown.footer"),
            rows: events.isEmpty
                ? [.text(
                    id: "countdown.empty",
                    title: AppStrings.localized("settings.countdown.empty"),
                    titleColor: .secondaryLabel
                )]
                : []
        )
        let add = ListSection(id: "countdown.add", rows: [
            .button(
                id: "countdown.add",
                title: AppStrings.localized("settings.countdown.add"),
                symbol: "calendar.badge.plus"
            ) { [weak self] in
                self?.addEvent()
            },
        ])
        return [introduction] + events.map(section(for:)) + [add]
    }

    private func section(for event: CountdownEvent) -> ListSection {
        let id = event.id.uuidString
        let nameLabel = AppStrings.localized("settings.countdown.eventName")
        var draft = titleDrafts[event.id] ?? CountdownTitleDraft(persistedTitle: event.title)
        draft.reconcile(persistedTitle: event.title)
        titleDrafts[event.id] = draft

        var rows = [
            ListRow.textField(
                id: "\(id).title",
                text: draft.text,
                placeholder: nameLabel,
                identifier: "settings.countdown.title.field",
                configure: { $0.autocapitalizationType = .sentences },
                onChange: { [weak self] text in
                    self?.titleDrafts[event.id]?.text = text
                    self?.reload()
                },
                onEndEditing: { [weak self] in self?.commitTitle(of: event) }
            )
            .icon("textformat", .systemBlue),
        ]
        if let error = draft.error {
            rows.append(.message(
                id: "\(id).error",
                text: error.localizedDescription,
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
            symbol: "trash",
            isDestructive: true
        ) { [weak self] in
            self?.confirmDeletion(of: event)
        })
        return ListSection(id: id, header: event.title, rows: rows)
    }

    private func addEvent() {
        let known = Set(store.countdownEvents.map(\.id))
        perform(AppStrings.localized("settings.countdown")) { try store.addCountdownEvent() }
        guard let added = store.countdownEvents.first(where: { known.contains($0.id) == false }) else { return }
        updatePropertiesIfNeeded()
        scrollToRow("\(added.id.uuidString).date")
    }

    override func saveDrafts() {
        // The field keeps what was typed, a space at the end included.
        for event in store.countdownEvents {
            // Only an edited one: another device may have changed the others
            // while this page was covered.
            guard let draft = titleDrafts[event.id], draft.isDirty,
                  let title = try? UserText.name(draft.text, of: .countdownEvent),
                  title != event.title else { continue }
            perform(AppStrings.localized("settings.countdown")) {
                try store.updateCountdownEvent(event, title: title)
            }
        }
    }

    private func commitTitle(of event: CountdownEvent) {
        titleDrafts[event.id]?.commit { title in
            context.feedbackRouter.perform(title: AppStrings.localized("settings.countdown")) {
                try store.updateCountdownEvent(event, title: title)
            } != nil
        }
        reload()
    }

    private func confirmDeletion(of event: CountdownEvent) {
        view.endEditing(true)
        confirm(
            title: AppStrings.localized("settings.countdown.delete.confirm.title"),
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
