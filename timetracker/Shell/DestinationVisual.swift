import UIKit

/// Symbol and color of a top-level destination.
struct DestinationVisual {
    let symbolName: String
    let tint: UIColor

    /// Keeps its color in bars, which draw images in their own.
    var image: UIImage? {
        UIImage(systemName: symbolName)?.withTintColor(tint, renderingMode: .alwaysOriginal)
    }

    static let settings = DestinationVisual(symbolName: "gearshape.fill", tint: .systemTeal)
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
