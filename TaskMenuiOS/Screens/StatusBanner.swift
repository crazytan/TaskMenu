import SwiftUI

/// The banner under the title: an error, being offline, or changes that wait
/// for something. Nothing while all is well.
struct StatusBanner: View {
    let state: AppState

    var body: some View {
        if let error = state.errorMessage {
            banner(
                error, symbol: state.isOffline ? "icloud.slash" : "exclamationmark.triangle.fill",
                color: state.isOffline ? .readableOrange : .red
            ) {
                Button("Dismiss", systemImage: "xmark") { state.errorMessage = nil }.labelStyle(.iconOnly)
            }
        } else if isWaiting, let message = state.pendingEditStatusMessage {
            banner(
                message, symbol: state.isOffline ? "icloud.slash" : "arrow.triangle.2.circlepath",
                color: .readableOrange
            ) {
                if state.pendingSignOut != nil { Button("Cancel") { state.cancelPendingSignOut() } }
            }
        }
    }

    /// Online, changes are sent within a second: not worth a line that moves
    /// the rows down and up again.
    private var isWaiting: Bool {
        state.isOffline || state.pendingSignOut != nil || !state.pendingEditConflicts.isEmpty
    }

    private func banner(
        _ text: String, symbol: String, color: Color, @ViewBuilder button: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            button()
        }
        .buttonStyle(.borderless)
        .tint(color)
        .font(.subheadline)
        .foregroundStyle(color)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background((color == .red ? color : .orange).opacity(0.14), in: .rect(cornerRadius: 14))
    }
}

extension Color {
    /// System orange is too pale for small text on a light background.
    static let readableOrange = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.6, green: 0.3, blue: 0, alpha: 1)
    })
}
