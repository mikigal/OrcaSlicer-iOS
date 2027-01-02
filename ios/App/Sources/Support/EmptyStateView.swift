import SwiftUI

extension Color {
    /// For units, hints and other secondary text. The system's secondary colour is too faint for the accessibility
    /// audit at normal text sizes.
    static let subdued = Color.primary.opacity(0.7)

    /// Behind white text on the main buttons. The system's blue is a little too light for that.
    static let action = Color(red: 0, green: 0.40, blue: 0.84)

    /// For text buttons on a plain or tinted background: the same blue in light mode, a brighter one in dark mode.
    static let actionText = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.45, green: 0.72, blue: 1, alpha: 1) : UIColor(red: 0, green: 0.36, blue: 0.78, alpha: 1) })

    /// For removing things, and for problems. The system's red is too light for text on white.
    static let warningText = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.55, blue: 0.51, alpha: 1) : UIColor(red: 0.76, green: 0.07, blue: 0.05, alpha: 1) })

    /// For the dot and the arrow at changed settings.
    static let changed = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.65, blue: 0.25, alpha: 1) : UIColor(red: 0.75, green: 0.34, blue: 0, alpha: 1) })
}

/// A screen with nothing to show yet.
struct EmptyStateView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let message: LocalizedStringKey

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message).foregroundStyle(Color.subdued)
        }
    }
}
