import UIKit

/// The running or final duration of a tracked interval. It ticks once a second
/// only while it is on screen and the interval is open.
final class ElapsedTimeLabel: UILabel {
    private var interval: (start: Date, end: Date?)?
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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    private func restart() {
        ticker?.cancel()
        ticker = nil
        refresh()
        guard window != nil, let interval, interval.end.map({ $0 <= Date() }) != true else { return }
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

    private func refresh() {
        guard let interval else { return }
        text = DurationFormatter.clock(TrackedTimePolicy.elapsedSeconds(
            startedAt: interval.start,
            endedAt: interval.end,
            now: Date()
        ))
    }
}
