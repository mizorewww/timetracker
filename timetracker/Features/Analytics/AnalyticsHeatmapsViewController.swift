import UIKit

/// The heatmaps chosen for Today, on a page of their own.
final class AnalyticsHeatmapsViewController: ListViewController {
    private let context: SceneContext
    private lazy var clock = PageClock { [weak self] in self?.reload() }
    private lazy var loader = ActivityHeatmapLoader { [weak self] in self?.reload() }

    init(context: SceneContext) {
        self.context = context
        super.init()
        title = AppStrings.localized("home.heatmap.title")
        navigationItem.largeTitleDisplayMode = .never
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clock.start()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        clock.stop()
    }

    override func makeSections() -> [ListSection] {
        let store = context.store
        clock.refresh(isLive: store.activeSegments.isEmpty == false)
        loader.refresh(from: store, now: clock.now)
        let isEmpty = store.todayHeatmapRenderableTaskIDs.isEmpty
        collectionView.accessibilityIdentifier = isEmpty ? "analytics.heatmaps.empty" : "analytics.heatmaps.view"
        contentUnavailableConfiguration = isEmpty ? Self.emptyConfiguration : nil
        guard isEmpty == false else { return [] }

        return ListSection.heatmaps(loader.snapshots, presenter: self)
    }

    private static var emptyConfiguration: UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.background.backgroundColor = .systemGroupedBackground
        configuration.image = UIImage(systemName: "square.grid.3x3")
        configuration.text = AppStrings.localized("analytics.heatmaps.empty.title")
        configuration.secondaryText = AppStrings.localized("analytics.heatmaps.empty.description")
        return configuration
    }
}

extension ListSection {
    /// One section per heatmap, or a spinner until `snapshots` have loaded.
    static func heatmaps(_ snapshots: [TaskActivityHeatmapSnapshot]?, presenter: UIViewController) -> [ListSection] {
        let header = SectionHeaderView.configuration(
            title: AppStrings.localized("home.heatmap.title"),
            subtitle: snapshots.map {
                String.localizedStringWithFormat(AppStrings.localized("home.heatmap.taskCount"), Int64($0.count))
            },
            identifier: "home.heatmaps.header",
            info: .heatmaps(snapshots ?? []),
            presenter: presenter
        )
        guard let snapshots else {
            return [ListSection(
                id: "heatmaps.loading", headerConfiguration: header, rows: [.loading(identifier: "home.heatmap.loadingCard")]
            )]
        }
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
