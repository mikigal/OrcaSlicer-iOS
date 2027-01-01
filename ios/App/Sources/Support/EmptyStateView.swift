import SwiftUI

/// A screen with nothing to show yet. The system's own description colour is too faint for the accessibility audit
/// at this text size, so it is set here.
struct EmptyStateView: View {
    let title: LocalizedStringKey
    let systemImage: String
    let message: LocalizedStringKey

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message).foregroundStyle(Color.primary.opacity(0.7))
        }
    }
}
