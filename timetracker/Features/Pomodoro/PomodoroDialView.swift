import SnapKit
import UIKit

/// The countdown: a ring that empties around the remaining time, above what is
/// being worked on. It ticks once a second only while it is on screen and the
/// deadline lies ahead.
final class PomodoroDialView: UIStackView {
    struct Content {
        let title: String
        var subtitle: String?
        let tint: UIColor
        let spokenLabel: String
        /// Localized format for the spoken remaining time.
        let spokenValueFormat: String
        /// Nil while nothing is counting down.
        var deadline: Date?
        /// Seconds left and the share of the phase they are.
        let remaining: (Date) -> (seconds: Int, fraction: Double)
        var onDeadline: (() -> Void)?
    }

    private let ring = PomodoroRingView()
    private let timeLabel = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var content: Content?
    private var ticker: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .center
        spacing = 4
        let rounded = UIFont.monospacedDigitSystemFont(ofSize: 48, weight: .bold).fontDescriptor
            .withDesign(.rounded)
        timeLabel.font = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(
            for: rounded.map { UIFont(descriptor: $0, size: 48) } ?? .systemFont(ofSize: 48, weight: .bold)
        )
        timeLabel.adjustsFontSizeToFitWidth = true
        timeLabel.minimumScaleFactor = 0.4
        timeLabel.textAlignment = .center
        titleLabel.font = Theme.font(.title2, weight: .bold)
        subtitleLabel.font = .preferredFont(forTextStyle: .subheadline)
        subtitleLabel.textColor = .secondaryLabel
        for label in [timeLabel, titleLabel, subtitleLabel] { label.adjustsFontForContentSizeCategory = true }
        for label in [titleLabel, subtitleLabel] {
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        ring.addSubview(timeLabel)
        timeLabel.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.equalToSuperview().inset(28)
        }
        for view in [ring, titleLabel, subtitleLabel] { addArrangedSubview(view) }
        setCustomSpacing(18, after: ring)
        ring.snp.makeConstraints { $0.size.equalTo(220) }
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
        accessibilityIdentifier = "pomodoro.timerFace"
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        ticker?.cancel()
    }

    func configure(_ content: Content) {
        self.content = content
        if titleLabel.text != content.title || titleLabel.textColor != content.tint {
            Motion.crossfade(titleLabel) { [titleLabel] in
                titleLabel.text = content.title
                titleLabel.textColor = content.tint
            }
        }
        if subtitleLabel.text != content.subtitle {
            Motion.crossfade(subtitleLabel) { [subtitleLabel] in subtitleLabel.text = content.subtitle }
        }
        subtitleLabel.hide(when: content.subtitle == nil)
        ring.tintColor = content.tint
        accessibilityLabel = content.spokenLabel
        restart()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        restart()
    }

    private func restart() {
        ticker?.cancel()
        ticker = nil
        refresh(isTick: false)
        guard window != nil, let deadline = content?.deadline, deadline > Date() else { return }
        ticker = Task { [weak self] in
            while Task.isCancelled == false {
                // Wake just after the remaining second changes.
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else {
                    self?.content?.onDeadline?()
                    return
                }
                try? await Task.sleep(for: .seconds(left - left.rounded(.down) + 0.01))
                guard Task.isCancelled == false else { return }
                self?.refresh(isTick: true)
            }
        }
    }

    private func refresh(isTick: Bool) {
        guard let content else { return }
        let remaining = content.remaining(Date())
        let time = DurationFormatter.clock(remaining.seconds)
        if isTick {
            timeLabel.text = time
        } else if timeLabel.text != time {
            Motion.crossfade(timeLabel) { [timeLabel] in timeLabel.text = time }
        }
        ring.setFraction(remaining.fraction, isTick: isTick)
        accessibilityValue = String(format: content.spokenValueFormat, DurationFormatter.spoken(remaining.seconds))
    }
}

private final class PomodoroRingView: UIView {
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private let lineWidth: CGFloat = 12

    override init(frame: CGRect) {
        super.init(frame: frame)
        for shape in [track, arc] {
            shape.fillColor = nil
            shape.lineWidth = lineWidth
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.updateColors() }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateColors()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath(
            arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
            radius: (min(bounds.width, bounds.height) - lineWidth) / 2,
            startAngle: -.pi / 2,
            endAngle: .pi * 1.5,
            clockwise: true
        ).cgPath
        for shape in [track, arc] {
            shape.frame = bounds
            shape.path = path
        }
    }

    /// Between ticks the ring moves evenly; a new phase settles in briefly.
    func setFraction(_ fraction: Double, isTick: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(window == nil || UIAccessibility.isReduceMotionEnabled)
        CATransaction.setAnimationDuration(isTick ? 1 : 0.45)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: isTick ? .linear : .easeInEaseOut))
        arc.strokeEnd = fraction
        // A round cap would leave a dot when nothing is left.
        arc.opacity = fraction > 0 ? 1 : 0
        CATransaction.commit()
    }

    private func updateColors() {
        track.strokeColor = UIColor.tertiarySystemFill.resolvedColor(with: traitCollection).cgColor
        arc.strokeColor = tintColor.resolvedColor(with: traitCollection).cgColor
    }
}
