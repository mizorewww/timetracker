import Foundation
import Observation

/// The period the Analytics pages look at and its data, shared by the home and
/// detail pages.
@Observable
final class AnalyticsSession {
    @ObservationIgnored let store: TimeTrackerStore
    private(set) var range = AnalyticsRange.today
    /// Nil follows the current period as time passes.
    private var selectedDate: Date?
    private var loaded: AnalyticsLoadedSnapshot?
    /// Set by the visible page before it reads anything else.
    @ObservationIgnored private(set) var now = Date()
    @ObservationIgnored private var monthAnchor: AnalyticsMonthNavigationAnchor?
    @ObservationIgnored private var loadingRequest: AnalyticsSnapshotRequest?
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(store: TimeTrackerStore) {
        self.store = store
    }

    deinit {
        loading?.cancel()
    }

    var referenceDate: Date {
        selectedDate ?? now
    }

    var isCurrentPeriod: Bool {
        range.isCurrentPeriod(referenceDate, liveNow: now)
    }

    /// Whether a running timer changes this period's figures every minute.
    var isLive: Bool {
        store.analyticsLiveRefreshBucket(for: evaluation) != nil
    }

    var periodTitle: String {
        AnalyticsPeriodText.title(for: range, date: referenceDate, liveNow: now)
    }

    private var evaluation: AnalyticsPeriodEvaluation {
        range.evaluation(referenceDate: referenceDate, liveNow: now)
    }

    func advance(to now: Date) {
        self.now = now
    }

    func select(_ range: AnalyticsRange) {
        self.range = range
        select(referenceDate)
    }

    func select(_ date: Date) {
        monthAnchor = nil
        follow(date)
    }

    func returnToCurrentPeriod() {
        select(Date())
    }

    func movePeriod(by value: Int) {
        now = Date()
        follow(AnalyticsPeriodNavigation.date(
            byMoving: value,
            range: range,
            referenceDate: referenceDate,
            liveNow: now,
            monthAnchor: &monthAnchor
        ))
    }

    private func follow(_ date: Date) {
        now = Date()
        selectedDate = range.isCurrentPeriod(date, liveNow: now) ? nil : date
    }

    /// What to show now; starts loading when that is not the selected period's
    /// latest data.
    func presentation() -> AnalyticsSnapshotPresentation {
        let evaluation = evaluation
        let range = range
        let presentation = AnalyticsSnapshotPresentation(
            store: store,
            range: range,
            evaluation: evaluation,
            loaded: loaded
        )
        if presentation.phase == .current {
            // Another period can take this one's place in the cache, so coming
            // back may have to load it again.
            loadingRequest = nil
            if loaded?.request != presentation.request { loaded = presentation.displayed }
        } else if loadingRequest != presentation.request {
            loadingRequest = presentation.request
            loading?.cancel()
            loading = Task { [weak self, store] in
                let result = await presentation.load(store: store, range: range, evaluation: evaluation)
                if let result { self?.loaded = result }
            }
        }
        return presentation
    }
}

struct AnalyticsLoadedSnapshot {
    let snapshot: AnalyticsSnapshot
    let request: AnalyticsSnapshotRequest
}

/// What an analytics page shows for its selected period: the store's exact
/// cached snapshot when there is one, else the last one the page loaded, and
/// how that relates to the current request. Shared by the analytics home and
/// category detail pages.
@MainActor
struct AnalyticsSnapshotPresentation {
    let request: AnalyticsSnapshotRequest
    let displayed: AnalyticsLoadedSnapshot?
    let phase: AnalyticsSnapshotPresentationPhase

    init(
        store: TimeTrackerStore,
        range: AnalyticsRange,
        evaluation: AnalyticsPeriodEvaluation,
        loaded: AnalyticsLoadedSnapshot?
    ) {
        let request = AnalyticsSnapshotRequest(
            range: range,
            evaluation: evaluation,
            revision: store.analyticsRevision,
            liveRefreshBucket: store.analyticsLiveRefreshBucket(for: evaluation)
        )
        let cached = store.cachedAnalyticsSnapshot(for: range, evaluation: evaluation)
            .map { AnalyticsLoadedSnapshot(snapshot: $0, request: request) }
        self.request = request
        displayed = cached ?? loaded
        phase = AnalyticsSnapshotPresentationPhase.resolve(
            loadedRequest: displayed?.request,
            currentRequest: request
        )
    }

    /// The snapshot for `request`, or nil when the load was cancelled.
    func load(
        store: TimeTrackerStore,
        range: AnalyticsRange,
        evaluation: AnalyticsPeriodEvaluation
    ) async -> AnalyticsLoadedSnapshot? {
        if let cached = store.cachedAnalyticsSnapshot(for: range, evaluation: evaluation) {
            return Task.isCancelled ? nil : AnalyticsLoadedSnapshot(snapshot: cached, request: request)
        }
        guard let snapshot = await store.loadAnalyticsSnapshot(for: range, evaluation: evaluation),
              Task.isCancelled == false
        else { return nil }
        return AnalyticsLoadedSnapshot(snapshot: snapshot, request: request)
    }
}

nonisolated enum AnalyticsSnapshotPresentationPhase: Equatable, Sendable {
    case initialLoading
    case loadingNewPeriod
    case refreshingVisiblePeriod
    case current

    static func resolve(
        loadedRequest: AnalyticsSnapshotRequest?,
        currentRequest: AnalyticsSnapshotRequest
    ) -> Self {
        guard let loadedRequest else { return .initialLoading }
        guard loadedRequest != currentRequest else { return .current }
        if loadedRequest.canRemainVisible(whileLoading: currentRequest) {
            return .refreshingVisiblePeriod
        }
        return .loadingNewPeriod
    }

    var isRefreshing: Bool {
        self != .current
    }

    var obscuresLoadedMetrics: Bool {
        self == .loadingNewPeriod
    }
}
