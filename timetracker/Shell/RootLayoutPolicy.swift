import CoreGraphics

/// Chooses the app shell from the space actually available, never from the
/// device model: an iPad in Split View has phone-sized width, and so does a
/// Mac window dragged narrow.
nonisolated enum RootLayoutPolicy {
    enum Shell: Equatable, Sendable {
        /// Tab bar over a single navigation stack.
        case compact
        /// Sidebar plus detail split.
        case regular
    }

    /// The one narrow/wide breakpoint in the app. Below it the split
    /// view cannot keep both columns usable, so the compact shell takes over.
    static let regularShellMinimumWidth: CGFloat = 720

    static func shell(forWidth width: CGFloat) -> Shell {
        width < regularShellMinimumWidth ? .compact : .regular
    }
}
