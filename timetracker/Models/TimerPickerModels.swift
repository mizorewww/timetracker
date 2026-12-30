import Foundation

enum TimerPickerMode: Equatable {
    case start
    case switchTimer
}

extension TimerPickerMode {
    var title: String {
        switch self {
        case .start:
            AppStrings.startTimer
        case .switchTimer:
            AppStrings.localized("home.switchTimer")
        }
    }

    var systemImage: String {
        switch self {
        case .start:
            "plus.circle"
        case .switchTimer:
            "arrow.left.arrow.right.circle"
        }
    }

    func footer(showsStop: Bool) -> String {
        switch self {
        case .start:
            AppStrings.localized("timer.picker.startFooter")
        case .switchTimer:
            AppStrings.localized(showsStop ? "timer.picker.switchOrStopFooter" : "timer.picker.switchFooter")
        }
    }
}
