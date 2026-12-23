import SwiftUI
import UIKit

/// Pickers still written in SwiftUI, for pushing onto a UIKit page. Each
/// function is replaced by its UIKit picker once that exists.
enum HostedPickers {
    static func taskPicker(
        context: SceneContext,
        selectedTaskID: UUID?,
        onSelect: @escaping (UUID) -> Void
    ) -> UIViewController {
        UIHostingController(rootView: TaskHierarchyPicker(
            store: context.store,
            mode: .singleSelection(selectedTaskID: selectedTaskID),
            onDismiss: {},
            onSelect: onSelect
        )
        .environment(context.feedbackRouter))
    }

    static func heatmapTaskPicker(context: SceneContext) -> UIViewController {
        UIHostingController(rootView: TodayHeatmapTaskSelectionView(
            store: context.store,
            feedbackRouter: context.feedbackRouter
        )
        .environment(context.feedbackRouter))
    }

    static func symbolPicker(
        symbol: String,
        colorHex: String,
        onChange: @escaping (_ symbol: String, _ colorHex: String) -> Void
    ) -> UIViewController {
        let controller = UIHostingController(rootView: HostedSymbolPicker(
            symbol: symbol,
            colorHex: colorHex,
            onChange: onChange
        ))
        controller.title = AppStrings.localized("editor.symbol.title")
        return controller
    }
}

private struct HostedSymbolPicker: View {
    @State var symbol: String
    @State var colorHex: String
    let onChange: (String, String) -> Void

    var body: some View {
        SymbolAndColorPicker(
            symbols: SymbolCatalog.symbolNames,
            searchKeywords: SymbolCatalog.searchKeywords,
            symbolName: $symbol,
            colorHex: $colorHex
        )
        .onChange(of: [symbol, colorHex]) { onChange(symbol, colorHex) }
    }
}

private struct TodayHeatmapTaskSelectionView: View {
    let store: TimeTrackerStore
    let feedbackRouter: AppSceneFeedbackRouter

    var body: some View {
        TaskHierarchyPicker(
            store: store,
            mode: .multipleSelection(
                selectedTaskIDs: Set(selectedTaskIDs),
                context: .todayHeatmap,
                maximumSelectionCount: AppPreferenceValueSanitizer.maximumTodayHeatmapTaskCount
            ),
            onDismiss: {},
            onSelect: toggleSelection
        )
        .safeAreaInset(edge: .bottom) {
            hiddenSelectionRecovery
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(AppStrings.localized("heatmap.picker.clear")) {
                    onChangeSelection([])
                }
                .disabled(selectedTaskIDs.isEmpty)
                .accessibilityIdentifier("settings.todayHeatmap.taskPicker.clear")
            }
        }
    }

    private func onChangeSelection(_ taskIDs: [UUID]) {
        feedbackRouter.perform(title: AppStrings.localized("heatmap.settings.title")) {
            try store.setTodayHeatmapTaskIDs(taskIDs)
        }
    }

    private var selectedTaskIDs: [UUID] {
        store.todayHeatmapSelectedTaskIDs
    }

    private var hiddenSelectedTaskIDs: Set<UUID> {
        let selectableTaskIDs = store.todayHeatmapSelectableTaskIDs
        return Set(selectedTaskIDs.filter { taskID in
            guard let task = store.task(for: taskID) else { return true }
            return store.isTaskVisible(task) == false ||
                selectableTaskIDs.contains(taskID) == false
        })
    }

    @ViewBuilder
    private var hiddenSelectionRecovery: some View {
        if hiddenSelectedTaskIDs.isEmpty == false {
            HStack(spacing: 12) {
                Label(
                    String.localizedStringWithFormat(
                        AppStrings.localized("heatmap.picker.hiddenSelectionCount"),
                        hiddenSelectedTaskIDs.count
                    ),
                    systemImage: "eye.slash"
                )
                .font(hiddenSelectionFont)
                .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Button(AppStrings.localized("heatmap.picker.removeHidden")) {
                    onChangeSelection(
                        OrderedTaskIDSelectionMutation.removing(
                            hiddenSelectedTaskIDs,
                            from: selectedTaskIDs
                        )
                    )
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("settings.todayHeatmap.taskPicker.removeHidden")
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    private var hiddenSelectionFont: Font {
        .callout
    }

    private func toggleSelection(_ taskID: UUID) {
        let updated = OrderedTaskIDSelectionMutation.toggling(
            taskID,
            in: selectedTaskIDs
        )
        guard updated.count <=
            AppPreferenceValueSanitizer.maximumTodayHeatmapTaskCount
        else {
            return
        }
        onChangeSelection(updated)
    }
}
