import ActivityKit
import Foundation
import SwiftUI

func activityForegroundColor(_ hex: String) -> Color {
    guard let components = HexColorParser.components(for: hex) else { return .white }
    let luminance = 0.2126 * linearSRGB(components.red)
        + 0.7152 * linearSRGB(components.green)
        + 0.0722 * linearSRGB(components.blue)
    return luminance > 0.179 ? .black : .white
}

private func linearSRGB(_ component: Double) -> Double {
    component <= 0.04045
        ? component / 12.92
        : pow((component + 0.055) / 1.055, 2.4)
}
