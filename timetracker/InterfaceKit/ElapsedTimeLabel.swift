import UIKit

/// The duration of a tracked interval: a clock while it runs, ticking once a
/// second while on screen, and plain hours and minutes once it is over.
final class ElapsedTimeLabel: UILabel {
    private var interval: (start: Date, end: Date?)?
    private var isOver: Bool { interval?.end.map { $0 <= Date() } ?? false }
    private var ticker: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        font = Theme.font(.body, monospacedDigits: true)
        adjustsFontForContentSizeCategory = true
        accessibilityTraits = .updatesFrequently
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        ticker?.cancel()
    }

    func configure(startedAt: Date, endedAt: Date?) {
        interval = (startedAt, endedAt)
        restart()
    }

    /// Holds the value shown, for a label about to disappear.
    func stop() {
        interval = nil
        restart()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    private func restart() {
        ticker?.cancel()
        ticker = nil
        refresh()
        guard window != nil, isOver == false, let interval else { return }
        ticker = Task { [weak self] in
            while Task.isCancelled == false {
                // Wake just after the interval's own second changes.
                let elapsed = Date().timeIntervalSince(interval.start)
                try? await Task.sleep(for: .seconds(1 - elapsed + elapsed.rounded(.down)))
                guard Task.isCancelled == false else { return }
                self?.refresh()
            }
        }
    }

    static func formattedText(startedAt: Date, endedAt: Date?, now: Date = Date()) -> String {
        if let endedAt, endedAt <= now {
            return DurationFormatter.compact(TrackedTimePolicy.elapsedSeconds(
                startedAt: startedAt, endedAt: endedAt, now: now
            ))
        }
        // Counts from the start itself, as the Live Activity does. With hours, or 18:25 would
        // read as a time of day beside those of the plan.
        let seconds = max(0, Int(now.timeIntervalSince(startedAt)))
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    private func refresh() {
        guard let interval else { return }
        text = Self.formattedText(startedAt: interval.start, endedAt: interval.end, now: Date())
    }
}
