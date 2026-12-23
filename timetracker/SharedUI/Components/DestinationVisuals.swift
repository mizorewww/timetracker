import UIKit

/// Symbol and solid-tile color of a top-level destination.
struct DestinationVisual {
    let symbolName: String
    let tint: UIColor

    static let settings = DestinationVisual(symbolName: "gearshape.fill", tint: .systemGray)
}

extension TimeTrackerStore.DesktopDestination {
    var visual: DestinationVisual {
        switch self {
        case .today: DestinationVisual(symbolName: "sun.max.fill", tint: .systemOrange)
        case .inbox: DestinationVisual(symbolName: "tray.fill", tint: .systemBlue)
        case .tasks: DestinationVisual(symbolName: "checklist", tint: .systemGreen)
        case .pomodoro: DestinationVisual(symbolName: "timer", tint: .systemPink)
        case .analytics: DestinationVisual(symbolName: "chart.bar.fill", tint: .systemPurple)
        }
    }
}
