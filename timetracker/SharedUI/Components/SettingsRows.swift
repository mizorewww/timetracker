import SwiftUI

/// Solid design-language tile for a settings or navigation row.
struct SettingsRowIcon: View {
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        AppIconTile(systemImage: systemImage, tint: tint, style: .solid, size: AppLayout.rowIconSize)
    }
}
