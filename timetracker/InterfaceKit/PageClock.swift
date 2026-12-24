import UIKit

/// The clock of a page, running while the page shows. `onTick` runs at the next
/// minute while something is live, or second if the page shows seconds,
/// otherwise at the next local day, and at once when the app returns to the
/// foreground or the system clock changes.
final class PageClock {
    private(set) var now = Date()
    private let onTick: () -> Void
    private var isLive = false
    private var showsSeconds = false
    private var deadline: Task<Void, Never>?
    private var changes: [Task<Void, Never>] = []

    init(onTick: @escaping () -> Void) {
        self.onTick = onTick
    }

    deinit {
        deadline?.cancel()
        changes.forEach { $0.cancel() }
    }

    func start() {
        guard changes.isEmpty else { return }
        changes = [
            Task { [weak self] in
                for await _ in SystemClockChanges.stream() { self?.tick() }
            },
            Task { [weak self] in
                let activations = NotificationCenter.default
                    .notifications(named: UIApplication.didBecomeActiveNotification).map { _ in () }
                for await _ in activations { self?.tick() }
            },
        ]
        tick()
    }

    func stop() {
        deadline?.cancel()
        changes.forEach { $0.cancel() }
        deadline = nil
        changes = []
    }

    /// Call after every refresh; reads the current time so a ledger write never
    /// shows a just-written stop date as still in the future.
    func refresh(isLive: Bool, showsSeconds: Bool = false) {
        now = max(now, Date())
        self.isLive = isLive
        self.showsSeconds = showsSeconds
        guard changes.isEmpty == false else { return }
        schedule()
    }

    private func tick() {
        now = Date()
        onTick()
        schedule()
    }

    private func schedule() {
        deadline?.cancel()
        let step: TimeInterval = showsSeconds ? 1 : 60
        let next = isLive
            // The next whole minute or second.
            ? Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate / step).rounded(.down) + 1) * step)
            : Calendar.current.dateInterval(of: .day, for: now)?.end
        guard let next else { return }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow)))
            guard Task.isCancelled == false else { return }
            self?.tick()
        }
    }
}
