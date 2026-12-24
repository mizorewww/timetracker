import SwiftUI

extension Color {
    /// Plain sRGB color for the widget, watch, and Live Activity. The app
    /// uses `UIColor.task(hex:)`, which also adapts to dark and light backgrounds,
    /// so this file is not in its target.
    init?(hex: String?) {
        guard let rgb = HexColorParser.components(for: hex) else { return nil }
        self.init(
            red: rgb.red,
            green: rgb.green,
            blue: rgb.blue
        )
    }
}
