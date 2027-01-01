import Foundation
import OSLog
import SwiftData
import UIKit

nonisolated enum CommittedMutationSystemProjectionSink:
    CaseIterable,
    Hashable,
    Sendable
{
    case widget
    case watch
    case liveActivity
    case notification

    /// The surfaces that display facts touched by `events`.
    static func sinks(showing events: Set<StoreDomainEvent>) -> Set<Self> {
        var sinks: Set<Self> = []
        for event in events {
            switch event {
            case .tasksChanged,
                 .ledgerChanged,
                 .pomodoroChanged,
                 .fullSync:
                return Set(allCases)
            case .preferenceChanged, .pageLinesChanged:
                sinks.formUnion([.widget, .watch])
            case .checklistChanged,
                 .countdownChanged,
                 .inboxChanged:
                break
            }
        }
        return sinks
    }
}

/// Projects committed store facts to the Widget, Watch, Live Activity and the
/// notification at the end of a Pomodoro phase, without making a durable mutation wait for their I/O.
///
/// Requests only mark sinks dirty. One drain task reads the committed store
/// once per pass and publishes to every sink that was dirty when the pass
/// began, so a burst of mutations collapses into one read. A sink that fails or
/// does not answer blocks neither the others nor the command; the next change publishes again.
@MainActor
final class CommittedMutationSystemProjectionScheduler {
    private static let logger = Logger(
        subsystem: AppIdentity.loggingSubsystem,
        category: "CommittedMutationProjection"
    )
    private static let widgetWriter = WidgetSnapshotProjectionWriter()

    /// Shared by every scene and system action.
    static let shared = CommittedMutationSystemProjectionScheduler()

    private var dirtySinks: Set<CommittedMutationSystemProjectionSink> = []
    private var drainTask: Task<Void, Never>?
    /// The newest one that each sink has yet to publish.
    private var pending: [CommittedMutationSystemProjectionSink: CommittedMutationSystemProjectionMaterialization] = [:]
    private var publishing: [CommittedMutationSystemProjectionSink: Task<Void, Never>] = [:]
    /// When more can be tapped in the Live Activity.
    private var settlesAt: Date?
    private var awake: Task<Void, Never>?
    /// The next one begins before this one ends, or the app would stop in between.
    private var background = UIBackgroundTaskIdentifier.invalid {
        willSet {
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
        }
    }

    func enqueue(
        events: Set<StoreDomainEvent>,
        forcedSinks: Set<CommittedMutationSystemProjectionSink> = []
    ) {
        let sinks = CommittedMutationSystemProjectionSink
            .sinks(showing: events)
            .union(forcedSinks)
        guard sinks.isEmpty == false else { return }
        dirtySinks.formUnion(sinks)
        guard drainTask == nil else { return }
        drainTask = Task { [weak self] in
            await self?.drain()
        }
        stayAwake()
    }

    /// The app may leave the screen at once, and would stop before the surfaces have it. The system ends
    /// an app that keeps the time it was given.
    private func stayAwake() {
        awake?.cancel()
        background = UIApplication.shared.beginBackgroundTask { self.sleep() }
        awake = Task {
            await waitForSurfaces(atMost: .seconds(10))
            await settle()
            if Task.isCancelled == false { sleep() }
        }
    }

    private func sleep() {
        awake?.cancel()
        background = .invalid
    }

    /// The Live Activity is drawn again only by the app, or by the system two minutes later.
    private func settle() async {
        guard let settlesAt, settlesAt > Date() else { return }
        try? await Task.sleep(for: .seconds(settlesAt.timeIntervalSinceNow))
        if Task.isCancelled == false { enqueue(events: [], forcedSinks: [.liveActivity]) }
    }

    /// Waits until the widget has its snapshot and the Live Activity its update. The system draws what was
    /// tapped as soon as the command returns, and after that not again for a minute or more.
    /// The command has committed, so a surface that does not answer only ends the wait.
    func waitForSurfaces(atMost limit: Duration = .seconds(5)) async {
        let (surfaces, wait) = AsyncStream<Never>.makeStream()
        Task {
            await drainTask?.value
            await publishing[.liveActivity]?.value
            wait.finish()
        }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            wait.finish()
        }
        for await _ in surfaces {}
        timeout.cancel()
    }

    private func drain() async {
        while dirtySinks.isEmpty == false {
            let sinks = dirtySinks
            dirtySinks.removeAll()
            await PerformanceSignpost.interval("mutation.systemProjections") {
                await project(to: sinks)
            }
        }
        drainTask = nil
    }

    private func project(
        to sinks: Set<CommittedMutationSystemProjectionSink>
    ) async {
        let materialization: CommittedMutationSystemProjectionMaterialization
        do {
            materialization = try await Self.materializeCommittedFacts(AppModelContainerFactory.shared)
        } catch {
            Self.logger.error(
                "System projection read failed: \(error.localizedDescription, privacy: .public)"
            )
            return
        }
        settlesAt = materialization.widgetSnapshot.board.settlesAt
        for sink in CommittedMutationSystemProjectionSink.allCases
            where sinks.contains(sink)
        {
            pending[sink] = materialization
            guard publishing[sink] == nil else { continue }
            let task = Task { await publishPending(to: sink) }
            publishing[sink] = task
            // The next pass goes on from what this one wrote.
            if sink == .widget { await task.value }
        }
    }

    private func publishPending(to sink: CommittedMutationSystemProjectionSink) async {
        while let materialization = pending.removeValue(forKey: sink) {
            do {
                try await Self.publish(sink, materialization)
            } catch {
                Self.logger.error(
                    "System projection publish failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
        publishing[sink] = nil
    }

    /// A model actor created on the main actor reads on the main thread, so
    /// the materializer is created off it.
    @concurrent
    private nonisolated static func materializeCommittedFacts(
        _ container: ModelContainer
    ) async throws -> CommittedMutationSystemProjectionMaterialization {
        try await CommittedMutationSystemSurfaceMaterializer(
            modelContainer: container
        )
        .materialize(
            now: Date(),
            // The installed app and its widget share the App Group with a test.
            previous: AppRuntimeEnvironment.isTestHost ? nil : SharedWidgetSnapshotStore().load()
        )
    }

    private static func publish(
        _ sink: CommittedMutationSystemProjectionSink,
        _ materialization: CommittedMutationSystemProjectionMaterialization
    ) async throws {
        switch sink {
        case .widget:
            // Projection failures never surface as command failures.
            try await widgetWriter.save(materialization.widgetSnapshot)
        case .watch:
            try WatchConnectivityBridge.shared.send(materialization.watchSnapshot)
        case .liveActivity:
            await publishLiveActivity(materialization.liveActivity)
        case .notification:
            // A test must not ask for permission.
            guard AppRuntimeEnvironment.isTestHost == false else { return }
            try await PomodoroPhaseNotification.schedule(materialization.phaseEnd)
            try await TaskReminderNotification.schedule(materialization.taskReminders)
        }
    }

    private static func publishLiveActivity(
        _ projection: CommittedMutationLiveActivityProjection
    ) async {
        #if !targetEnvironment(macCatalyst)
        await LiveActivityCoordinator.shared.apply(projection)
        #else
        _ = projection
        #endif
    }
}
