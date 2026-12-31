#if !targetEnvironment(macCatalyst)
import ActivityKit
import Observation
import OSLog

nonisolated enum LiveActivityStatus: Equatable, Sendable {
    /// Allowed, no running timer.
    case ready
    case active
    /// Live Activities are off in iOS Settings.
    case denied
    /// The user swiped the running timer's activity away.
    case removed
    /// ActivityKit rejected the request; the next projection retries.
    case failed
}

/// Keeps one Live Activity as long as anything is timed, showing the primary
/// running timer. Once the last one was stopped it is over: the system takes it off the
/// Dynamic Island at once, but leaves it on the Lock Screen for as long as asked.
/// Projections are applied one at a time; only the newest pending one runs.
@MainActor
@Observable
final class LiveActivityCoordinator {
    static let shared = LiveActivityCoordinator()

    private static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "LiveActivity"
    )

    private(set) var status: LiveActivityStatus

    @ObservationIgnored private let authorizationInfo = ActivityAuthorizationInfo()
    @ObservationIgnored private var pendingProjection: CommittedMutationLiveActivityProjection?
    @ObservationIgnored private var lastProjection: CommittedMutationLiveActivityProjection?
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    /// The timer last shown, and since when. If the user swiped it away, no new
    /// activity is requested until `retry()` or another timer; one that the
    /// system ended is requested again.
    @ObservationIgnored private var shown: (segmentID: UUID, requestedAt: Date)?
    /// How long the system keeps an activity running.
    private static let maximumActivityDuration: TimeInterval = 8 * 60 * 60
    /// For the next reconcile only: set by `retry()` and while the feature is off.
    @ObservationIgnored private var ignoresRemoval = false

    private init() {
        status = authorizationInfo.areActivitiesEnabled ? .ready : .denied
        let updates = authorizationInfo.activityEnablementUpdates
        authorizationTask = Task { @MainActor [weak self] in
            for await enabled in updates {
                guard let self else { return }
                if enabled {
                    if status == .denied {
                        retry()
                    }
                } else {
                    status = .denied
                    ignoresRemoval = true
                }
            }
        }
    }

    /// Applies `projection` and waits until it and any newer pending one are
    /// applied.
    func apply(_ projection: CommittedMutationLiveActivityProjection) async {
        pendingProjection = projection
        if applyTask == nil {
            applyTask = Task { @MainActor [weak self] in
                await self?.drain()
            }
        }
        while let applyTask {
            await applyTask.value
        }
    }

    func retry() {
        // Nothing projected yet: there is no activity to restore, but the
        // status must follow re-enabled Live Activities.
        guard let lastProjection else {
            status = authorizationInfo.areActivitiesEnabled ? .ready : .denied
            return
        }
        ignoresRemoval = true
        Task { @MainActor [weak self] in
            await self?.apply(lastProjection)
        }
    }

    private func drain() async {
        while let projection = pendingProjection {
            pendingProjection = nil
            lastProjection = projection
            await reconcile(projection)
        }
        applyTask = nil
    }

    private func reconcile(_ projection: CommittedMutationLiveActivityProjection) async {
        let ignoresRemoval = ignoresRemoval
        self.ignoresRemoval = false
        let activities = Activity<TimeTrackingActivityAttributes>.activities
        guard case var .active(timer) = projection else {
            var stopped: LiveActivityTimer?
            if case let .stopped(timer) = projection { stopped = timer }
            // One that already shows it goes when it was told to.
            for activity in activities
                where stopped == nil || activity.activityState != .ended || activity.content.state.segmentID != stopped?.segmentID
            {
                await activity.end(
                    stopped.map { ActivityContent(state: $0, staleDate: nil) },
                    dismissalPolicy: stopped?.settlesAt.map { .after($0) } ?? .immediate
                )
            }
            shown = nil
            status = authorizationInfo.areActivitiesEnabled ? .ready : .denied
            return
        }

        let running = activities.filter { [.pending, .active, .stale].contains($0.activityState) }
        // One that the system ended stays on the Lock Screen for hours.
        for activity in activities
            where activity.activityState == .ended && activity.content.state.segmentID != timer.segmentID
        {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        // One that is young enough goes on with the next timer: a new one takes seconds to appear.
        var current = running.first { $0.content.state.segmentID == timer.segmentID }
            ?? running.first { $0.attributes.requestedAt.addingTimeInterval(Self.maximumActivityDuration / 2) > Date() }
        let now = Date()
        if let state = current?.content.state, state.previousTaskID != timer.previousTaskID, timer.settlesAt == nil {
            timer.settlesAt = now.addingTimeInterval(TimerPlaces.hold)
        }
        // The system takes this for two minutes from now if it is sooner.
        let staleDate = timer.settlesAt.flatMap { $0 > now ? $0 : nil }
        let content = ActivityContent(state: timer, staleDate: staleDate)
        if current == nil {
            // Before asking who removed it: turning the feature off removes it
            // too, and that is still so when it is back on.
            guard authorizationInfo.areActivitiesEnabled else {
                status = .denied
                self.ignoresRemoval = true
                return
            }
            let dismissed = activities.first {
                $0.activityState == .dismissed && $0.content.state.segmentID == timer.segmentID
            }
            let last = shown ?? dismissed.map { (timer.segmentID, $0.attributes.requestedAt) }
            if ignoresRemoval == false, let last, last.segmentID == timer.segmentID,
               last.requestedAt.addingTimeInterval(Self.maximumActivityDuration) > Date()
            {
                // For good, not only until the system would have ended it.
                shown = (timer.segmentID, .distantFuture)
                status = .removed
                return
            }
            do {
                current = try Activity.request(
                    attributes: TimeTrackingActivityAttributes(requestedAt: Date()), content: content, pushType: nil
                )
            } catch {
                Self.logger.error(
                    "Failed to start Live Activity: \(String(describing: error), privacy: .public)"
                )
                // In the background an app can only change the one it has.
                current = running.first
            }
        }
        guard let current else {
            status = .failed
            // Nothing was requested in place of the one that is gone.
            self.ignoresRemoval = true
            return
        }
        await current.update(content)
        for activity in activities where activity.id != current.id {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        shown = (timer.segmentID, current.attributes.requestedAt)
        status = .active
    }
}
#endif
