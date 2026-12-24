import UIKit

/// Store counts, destructive maintenance and app information.
final class AdvancedSettingsViewController: SettingsPageViewController {
    override func makeSections() -> [ListSection] {
        [
            ListSection(
                id: "maintenance",
                header: AppStrings.localized("settings.maintenance"),
                rows: [
                    value("tasks", AppStrings.tasks, store.tasks.count.formatted())
                        .icon("checklist", .systemBlue),
                    value(
                        "timeRecords",
                        AppStrings.localized("settings.timeRecords"),
                        store.ledgerDomainStore.readableSnapshots.count.formatted()
                    )
                    .icon("clock", .systemOrange),
                    value("pomodoros", AppStrings.pomodoro, store.pomodoroRuns.count.formatted())
                        .icon("timer", .systemRed),
                    value(
                        "cloudAccount",
                        AppStrings.localized("settings.cloudAccount"),
                        store.syncStatus.accountStatus
                    )
                    .icon("person.crop.circle.badge.checkmark", .systemGreen),
                    value(
                        "cloudContainer",
                        AppStrings.localized("settings.icloudContainer"),
                        store.syncStatus.containerIdentifier
                    )
                    .icon("shippingbox", .systemCyan),
                ]
            ),
            ListSection(id: "destructive", rows: destructiveRows),
            ListSection(
                id: "about",
                header: AppStrings.localized("settings.about"),
                footer: AppStrings.localized("settings.about.footer"),
                rows: [
                    appRow,
                    value("branch", AppStrings.localized("settings.about.branch"), AppBuildInfo.gitBranch)
                        .icon("point.3.connected.trianglepath.dotted", .systemPurple),
                    value(
                        "commit",
                        AppStrings.localized("settings.about.commit"),
                        AppBuildInfo.gitCommit + (AppBuildInfo.isDirtyBuild ? " *" : "")
                    )
                    .icon("chevron.left.forwardslash.chevron.right", .systemOrange),
                    value("built", AppStrings.localized("settings.about.built"), AppBuildInfo.buildDate)
                        .icon("hammer", .systemGray),
                ]
            ),
        ]
    }

    private func value(_ id: String, _ title: String, _ value: String) -> ListRow {
        .text(id: id, title: title, value: value).copyable(value)
    }

    private var appRow: ListRow {
        ListRow(id: "app", content: "app", configuration: { state in
            var content = UIListContentConfiguration.subtitleCell()
            content.text = AppBuildInfo.displayName
            content.textProperties.font = .preferredFont(forTextStyle: .headline)
            content.secondaryText = String(
                format: AppStrings.localized("settings.about.versionFormat"),
                AppBuildInfo.versionSummary
            )
            content.secondaryTextProperties.color = .secondaryLabel
            content.image = .appIcon
            content.imageProperties.maximumSize = CGSize(width: 58, height: 58)
            content.imageProperties.cornerRadius = 14
            return content.updated(for: state)
        }).copyable(AppBuildInfo.versionSummary)
    }

    // MARK: - Destructive actions

    private var destructiveRows: [ListRow] {
        var rows: [ListRow] = []
        #if DEBUG
        if AppDemoDataConfiguration.usesDemoStore {
            rows.append(destructiveRow("settings.rebuildDemoData", "arrow.clockwise", dialog: "dialog.rebuildDemo") {
                try $0.replaceWithDemoData()
            })
        }
        #endif
        rows.append(destructiveRow("settings.resetData", "trash.slash", dialog: "dialog.resetData") {
            try $0.clearAllData()
        })
        return rows
    }

    private func destructiveRow(
        _ titleKey: String,
        _ symbol: String,
        dialog: String,
        perform action: @escaping (TimeTrackerStore) throws -> Void
    ) -> ListRow {
        .button(
            id: titleKey,
            title: AppStrings.localized(titleKey),
            symbol: symbol,
            isDestructive: true
        ) { [weak self] in
            self?.confirm(
                title: AppStrings.localized("\(dialog).title"),
                message: AppStrings.localized("\(dialog).message"),
                actionTitle: AppStrings.localized("\(dialog).confirm")
            ) {
                guard let context = self?.context else { return }
                context.feedbackRouter.perform { try action(context.store) }
            }
        }
    }
}
