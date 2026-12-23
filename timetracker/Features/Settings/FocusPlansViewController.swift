import UIKit

/// Creates, edits and deletes the Pomodoro plans.
final class FocusPlansViewController: SettingsPageViewController {
    /// Names being typed; they are saved when editing ends.
    private var nameDrafts: [UUID: String] = [:]

    override func makeSections() -> [ListSection] {
        let plans = store.preferences.pomodoroPlans
        let empty = ListSection(id: "empty", rows: [
            .text(
                id: "empty",
                title: AppStrings.localized("pomodoro.emptyPlans"),
                titleColor: .secondaryLabel
            ),
        ])
        let add = ListSection(id: "add", footer: AppStrings.localized("settings.pomodoro.footer"), rows: [
            .button(
                id: "add",
                title: AppStrings.localized("pomodoro.addPlan"),
                symbol: "plus.circle.fill"
            ) { [weak self] in
                self?.addPlan()
            },
        ])
        return (plans.isEmpty ? [empty] : plans.map(section(for:))) + [add]
    }

    override func saveDrafts() {
        for (planID, name) in nameDrafts { update(planID) { $0.name = name } }
    }

    private func section(for plan: PomodoroPlan) -> ListSection {
        let id = plan.id.uuidString
        return ListSection(id: id, header: plan.displayName, rows: [
            .textField(
                id: "\(id).name",
                text: nameDrafts[plan.id] ?? plan.name,
                placeholder: AppStrings.localized("pomodoro.planName"),
                configure: { $0.autocapitalizationType = .sentences },
                onChange: { [weak self] in self?.nameDrafts[plan.id] = $0 },
                onEndEditing: { [weak self] in
                    guard let name = self?.nameDrafts.removeValue(forKey: plan.id) else { return }
                    self?.update(plan.id) { $0.name = name }
                }
            )
            .icon("textformat", .systemBlue),
            .text(
                id: "\(id).symbol",
                title: AppStrings.localized("editor.task.symbolColor"),
                value: TaskColorPalette.accessibilityName(for: plan.colorHex),
                showsDisclosure: true,
                identifier: "symbol.picker.open.pomodoro.\(id)"
            ) { [weak self] in
                self?.chooseSymbol(for: plan)
            }
            .icon(plan.iconName, UIColor(hex: plan.colorHex) ?? .systemPink),
            minutesRow("focusMinutes", "pomodoro.focus", plan, \.focusMinutes).icon("brain.head.profile", .systemIndigo),
            minutesRow("shortBreakMinutes", "pomodoro.shortBreak", plan, \.shortBreakMinutes).icon("cup.and.saucer", .systemMint),
            minutesRow("longBreakMinutes", "pomodoro.longBreak", plan, \.longBreakMinutes).icon("moon.zzz", .systemOrange),
            .stepper(
                id: "\(id).rounds",
                title: AppStrings.localized("pomodoro.rounds"),
                subtitle: plan.rounds.formatted(),
                value: plan.rounds,
                range: PomodoroPlan.roundRange
            ) { [weak self] rounds in
                self?.update(plan.id) { $0.rounds = rounds }
            }
            .icon("repeat", .systemPink),
            .button(
                id: "\(id).delete",
                title: AppStrings.localized("pomodoro.deletePlan"),
                symbol: "trash",
                isDestructive: true
            ) { [weak self] in
                self?.confirmDeletion(of: plan.id)
            },
        ])
    }

    private func minutesRow(
        _ id: String,
        _ titleKey: String,
        _ plan: PomodoroPlan,
        _ minutes: WritableKeyPath<PomodoroPlan, Int>
    ) -> ListRow {
        .picker(
            id: "\(plan.id.uuidString).\(id)",
            title: AppStrings.localized(titleKey),
            options: PomodoroPlan.minuteOptions.map {
                ($0, String(format: AppStrings.localized("common.minutes"), $0))
            },
            selection: PomodoroPlan.normalizedMinute(plan[keyPath: minutes])
        ) { [weak self] value in
            self?.update(plan.id) { $0[keyPath: minutes] = value }
        }
    }

    private func addPlan() {
        let plan = PomodoroPlan.newPlan
        updatePlans { $0.append(plan) }
        updatePropertiesIfNeeded()
        scrollToRow("\(plan.id.uuidString).focusMinutes")
    }

    private func chooseSymbol(for plan: PomodoroPlan) {
        let picker = SymbolPickerViewController(
            symbolName: plan.iconName,
            colorHex: plan.colorHex
        ) { [weak self] symbol, colorHex in
            self?.update(plan.id) {
                $0.iconName = symbol
                $0.colorHex = colorHex
            }
        }
        navigationController?.pushViewController(picker, animated: true)
    }

    private func confirmDeletion(of planID: UUID) {
        view.endEditing(true)
        confirm(
            title: AppStrings.localized("pomodoro.deletePlan.confirm.title"),
            message: AppStrings.localized("pomodoro.deletePlan.confirm.message"),
            actionTitle: AppStrings.localized("pomodoro.deletePlan")
        ) { [weak self] in
            self?.updatePlans { $0.removeAll { $0.id == planID } }
        }
    }

    private func update(_ planID: UUID, _ change: (inout PomodoroPlan) -> Void) {
        updatePlans { plans in
            guard let index = plans.firstIndex(where: { $0.id == planID }) else { return }
            change(&plans[index])
            plans[index] = plans[index].normalized()
        }
    }

    private func updatePlans(_ change: (inout [PomodoroPlan]) -> Void) {
        var plans = store.preferences.pomodoroPlans
        change(&plans)
        perform(SettingsCategory.focus.title) { try store.setPomodoroPlans(plans) }
    }
}
