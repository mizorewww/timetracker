import UIKit

/// The heatmaps chosen for Today, on a page of their own.
final class AnalyticsHeatmapsViewController: ListViewController {
    private let context: SceneContext
    private var heatmaps = ActivityHeatmapCache()

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.localized("home.heatmap.title")
        navigationItem.largeTitleDisplayMode = .never
    }

    override func makeSections() -> [ListSection] {
        let store = context.store
        clock.refresh(isLive: store.activeSegments.isEmpty == false)
        let snapshots = heatmaps.snapshots(from: store, now: clock.now)
        let isEmpty = snapshots.isEmpty
        collectionView.accessibilityIdentifier = isEmpty ? "analytics.heatmaps.empty" : "analytics.heatmaps.view"
        contentUnavailableConfiguration = isEmpty ? emptyConfiguration : nil
        return ListSection.heatmaps(snapshots, presenter: self)
    }

    private var emptyConfiguration: UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.background.backgroundColor = .systemGroupedBackground
        configuration.image = UIImage(systemName: "square.grid.3x3")
        configuration.text = AppStrings.localized("analytics.heatmaps.empty.title")
        configuration.secondaryText = AppStrings.localized("analytics.heatmaps.empty.description")
        configuration.button = .borderedProminent()
        configuration.button.title = AppStrings.localized("analytics.heatmaps.empty.openSettings")
        configuration.buttonProperties.primaryAction = UIAction { [context] _ in
            context.presentationRouter.present(.settings(.general))
        }
        return configuration
    }
}

extension ListSection {
    /// One section per heatmap.
    static func heatmaps(_ snapshots: [TaskActivityHeatmapSnapshot], presenter: UIViewController) -> [ListSection] {
        let header = SectionHeaderView.configuration(
            title: AppStrings.localized("home.heatmap.title"),
            subtitle: String.localizedStringWithFormat(
                AppStrings.localized("home.heatmap.taskCount"), Int64(snapshots.count)
            ),
            identifier: "home.heatmaps.header",
            info: .heatmaps(snapshots),
            presenter: presenter
        )
        return snapshots.enumerated().map { index, snapshot in
            ListSection(
                id: "heatmap.\(snapshot.taskID)",
                headerConfiguration: index == 0 ? header : nil,
                rows: [ListRow(
                    id: "heatmap.\(snapshot.taskID)",
                    configuration: { _ in
                        ViewConfiguration<ActivityHeatmapCardView>(make: { ActivityHeatmapCardView() }) {
                            $0.configure(snapshot)
                        }
                    },
                    identifier: "home.heatmap.card.\(snapshot.taskID.uuidString)"
                )]
            )
        }
    }
}
