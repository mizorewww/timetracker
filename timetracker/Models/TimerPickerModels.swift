import Foundation

enum TimerPickerMode: Equatable {
    case start
    case startAnother
    case switchTimer
}

enum TimerPickerSelectionCommand: Equatable {
    case alreadyRunning
    case start
    case switchTimer
}

enum TimerPickerSelectionOutcome: Equatable {
    case alreadyRunning
    case started
    case switched
    case failed

    var shouldDismissPicker: Bool {
        self == .started || self == .switched
    }
}

extension TimerPickerMode {
    var title: String {
        switch self {
        case .start:
            AppStrings.startTimer
        case .startAnother:
            AppStrings.localized("home.startAnotherTimer")
        case .switchTimer:
            AppStrings.localized("home.switchTimer")
        }
    }

    var systemImage: String {
        switch self {
        case .start, .startAnother:
            "plus.circle"
        case .switchTimer:
            "arrow.left.arrow.right.circle"
        }
    }

    var footer: String {
        switch self {
        case .start:
            AppStrings.localized("timer.picker.startFooter")
        case .startAnother:
            AppStrings.localized("timer.picker.parallelFooter")
        case .switchTimer:
            AppStrings.localized("timer.picker.switchFooter")
        }
    }
}
