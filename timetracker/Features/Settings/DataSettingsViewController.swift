import UIKit

/// JSON export and iCloud sync.
final class DataSettingsViewController: SettingsPageViewController, UIDocumentPickerDelegate {
    private var hasExported = false
    private var isCheckingSync = false
    private let exportURL = FileManager.default.temporaryDirectory
        .appending(path: "time-tracker-user-data.json")

    override func makeSections() -> [ListSection] {
        AppCloudSync.isAvailable ? [dataSection, syncSection] : [dataSection]
    }

    private var dataSection: ListSection {
        var rows = [
            ListRow.button(
                id: "export",
                title: AppStrings.localized("settings.exportJSON")
            ) { [weak self] in
                self?.export()
            }
            .icon("curlybraces.square", .tintColor),
        ]
        if hasExported {
            rows.append(.message(
                id: "exported",
                text: AppStrings.localized("settings.export.saved"),
                symbol: "checkmark.circle.fill",
                color: .systemGreen
            ))
        }
        return ListSection(
            id: "data",
            header: AppStrings.localized("settings.data"),
            footer: AppStrings.localized("settings.data.footer"),
            rows: rows
        )
    }

    private var syncSection: ListSection {
        let store = store
        let preferences = store.preferences
        let status = store.syncStatus
        let feedback = status.feedback(
            preferences: preferences,
            isChecking: isCheckingSync,
            activity: store.lastSyncActivity
        )
        let storage = if preferences.cloudSyncEnabled, case .unavailable = status.accountCheck {
            AppStrings.localized("settings.localUntilSignedIn")
        } else if preferences.cloudSyncEnabled {
            status.isCloudBacked ? "iCloud" : AppStrings.localized("settings.localWillRetryCloud")
        } else {
            AppStrings.localized("settings.local")
        }
        return ListSection(
            id: "sync",
            header: AppStrings.localized("settings.sync"),
            footer: AppStrings.localized("settings.sync.footer"),
            rows: [
                ListRow.text(id: "status", title: feedback.title, subtitle: feedback.message)
                    .icon(feedback.state.symbolName, feedback.state.tint),
                .toggle(
                    id: "icloud",
                    title: AppStrings.localized("settings.icloud"),
                    isOn: preferences.cloudSyncEnabled
                ) { value in
                    store.setCloudSyncEnabled(value)
                }
                .icon("icloud", .systemBlue),
                .text(id: "storage", title: AppStrings.localized("settings.currentStorage"), value: storage)
                    .icon("externaldrive.connected.to.line.below", .systemCyan),
                .text(
                    id: "account",
                    title: AppStrings.localized("settings.cloudAccount"),
                    value: status.accountStatus
                )
                .icon(
                    status.accountCheck == .available
                        ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                    .systemGreen
                ),
                .button(
                    id: "check",
                    title: AppStrings.localized(isCheckingSync ? "settings.checking" : "settings.checkSync"),
                    isEnabled: isCheckingSync == false
                ) { [weak self] in
                    self?.checkSync()
                }
                .icon("arrow.clockwise", isCheckingSync ? .tertiaryLabel : .tintColor),
            ]
        )
    }

    private func checkSync() {
        isCheckingSync = true
        reload()
        Task {
            await store.refreshCloudAccountStatus()
            isCheckingSync = false
            reload()
        }
    }

    // MARK: - Export

    private func export() {
        hasExported = false
        reload()
        context.feedbackRouter.perform(title: AppStrings.localized("settings.exportJSON")) {
            try Data(store.jsonExport().utf8).write(to: exportURL, options: .atomic)
            let picker = UIDocumentPickerViewController(forExporting: [exportURL], asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        }
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt _: [URL]) {
        hasExported = true
        reload()
        removeExport()
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        removeExport()
    }

    private func removeExport() {
        try? FileManager.default.removeItem(at: exportURL)
    }
}

private extension SyncFeedbackState {
    var tint: UIColor {
        switch self {
        case .available, .recentlySynced: .systemGreen
        case .syncing: .systemBlue
        case .offline, .needsRestart: .systemOrange
        case .failed, .temporaryStore: .systemRed
        case .localOnly: .systemGray
        }
    }
}
