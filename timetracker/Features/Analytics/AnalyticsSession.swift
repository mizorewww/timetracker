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

    /// What to show now: the period's latest data when the store has it, else
    /// what was shown last while that loads.
    func presentation() -> AnalyticsPresentation {
        let (range, evaluation) = (range, evaluation)
        let request = AnalyticsSnapshotRequest(
            range: range,
            evaluation: evaluation,
            revision: store.analyticsRevision,
            liveRefreshBucket: store.analyticsLiveRefreshBucket(for: evaluation)
        )
        if loaded?.request != request,
           let cached = store.cachedAnalyticsSnapshot(for: range, evaluation: evaluation)
        {
            loaded = AnalyticsLoadedSnapshot(snapshot: cached, request: request)
        }
        let isCurrent = loaded?.request == request
        if isCurrent {
            // Another period can take this one's place in the cache, so coming
            // back may have to load it again.
            loadingRequest = nil
        } else if loadingRequest != request {
            loadingRequest = request
            loading?.cancel()
            loading = Task { [weak self, store] in
                guard let snapshot = await store.loadAnalyticsSnapshot(for: range, evaluation: evaluation),
                      Task.isCancelled == false
                else { return }
                self?.loaded = AnalyticsLoadedSnapshot(snapshot: snapshot, request: request)
            }
        }
        return AnalyticsPresentation(
            loaded: loaded,
            isRefreshing: isCurrent == false,
            isStale: loaded?.request.canRemainVisible(whileLoading: request) == false
        )
    }
}

struct AnalyticsLoadedSnapshot {
    let snapshot: AnalyticsSnapshot
    let request: AnalyticsSnapshotRequest
}

struct AnalyticsPresentation {
    let loaded: AnalyticsLoadedSnapshot?
    let isRefreshing: Bool
    /// Whether `loaded` belongs to another period than the selected one.
    let isStale: Bool
}
