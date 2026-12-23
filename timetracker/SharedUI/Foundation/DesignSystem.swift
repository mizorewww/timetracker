import SwiftUI

// What the last SwiftUI sheet (AI task planning) still uses.

enum AppLayout {
    static let minimumInteractiveTarget: CGFloat = 44
}

enum AppMotion {
    static let stateChange = Animation.snappy(duration: 0.22)
}

extension Color {
    init?(hex: String?) {
        guard let color = UIColor(hex: hex) else { return nil }
        self.init(uiColor: color)
    }
}

extension View {
    func platformSheetFrame(width _: CGFloat, height _: CGFloat) -> some View {
        self
    }

    func appSheetListStyle() -> some View {
        listStyle(.insetGrouped)
    }

    func appInlineNavigationTitle() -> some View {
        navigationBarTitleDisplayMode(.inline)
    }
}
