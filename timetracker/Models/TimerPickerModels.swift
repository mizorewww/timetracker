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

    var footer: String {
        switch self {
        case .start:
            AppStrings.localized("timer.picker.startFooter")
        case .switchTimer:
            AppStrings.localized("timer.picker.switchFooter")
        }
    }
}
