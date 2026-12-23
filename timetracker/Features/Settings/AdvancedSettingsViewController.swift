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
                        store.allSegments.count.formatted()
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
        if AppDemoDataConfiguration.allowsDemoDataMutation {
            rows.append(destructiveRow("settings.rebuildDemoData", "arrow.clockwise", .rebuildDemo))
        }
        if hasDemoData {
            rows.append(destructiveRow("settings.clearDemoData", "trash", .clearDemo))
        }
        #endif
        rows.append(destructiveRow("settings.resetData", "trash.slash", .resetAllData))
        return rows
    }

    private func destructiveRow(
        _ titleKey: String,
        _ symbol: String,
        _ confirmation: SettingsDestructiveConfirmation
    ) -> ListRow {
        .button(
            id: titleKey,
            title: AppStrings.localized(titleKey),
            symbol: symbol,
            isDestructive: true
        ) { [weak self] in
            self?.confirm(
                title: AppStrings.localized(confirmation.titleKey),
                message: AppStrings.localized(confirmation.messageKey),
                actionTitle: AppStrings.localized(confirmation.confirmKey)
            ) {
                self?.run(confirmation)
            }
        }
    }

    private func run(_ confirmation: SettingsDestructiveConfirmation) {
        context.feedbackRouter.perform {
            switch confirmation {
            #if DEBUG
            case .rebuildDemo: try store.replaceWithDemoData()
            case .clearDemo: try store.clearDemoData()
            #endif
            case .resetAllData: try store.clearAllData()
            }
        }
    }

    #if DEBUG
    /// Offers the cleanup while any synthetic row is present.
    private var hasDemoData: Bool {
        store.tasks.contains { SyntheticDataOrigin.marks($0.deviceID) } ||
            store.allSegments.contains { SyntheticDataOrigin.marks($0.deviceID) } ||
            store.pomodoroRuns.contains { SyntheticDataOrigin.marks($0.deviceID) } ||
            store.countdownEvents.contains { SyntheticDataOrigin.marks($0.deviceID) } ||
            store.checklistItems.contains { SyntheticDataOrigin.marks($0.deviceID) } ||
            store.inboxItems.contains { SyntheticDataOrigin.marks($0.deviceID) }
    }
    #endif
}
