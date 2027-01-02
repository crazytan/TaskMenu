import SwiftUI

/// How the lists and the tasks share the window.
enum MainLayout {
    /// One screen at a time: iPhone upright, and a narrow iPad window.
    case stack
    /// iPhone on its side: the lists and the tasks.
    case pair
    /// iPad: the lists in the sidebar, and the tasks.
    case panes

    init(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) {
        if vertical == .compact {
            self = .pair
        } else {
            self = horizontal == .regular ? .panes : .stack
        }
    }

    private static let minListWidth: CGFloat = 320

    /// Whether the sidebar fits beside the tasks. Upright it stays behind its
    /// button.
    static func hasRoomForSidebar(in window: CGSize, sidebarWidth: CGFloat) -> Bool {
        window.width > window.height && window.width >= sidebarWidth + minListWidth
    }
}

/// Changing the layout builds the screens anew, which would close a sheet and
/// lose what was typed in it. The change waits while one is open.
@MainActor
@Observable
final class LayoutHold {
    private var holders: Set<UUID> = []
    var isHeld: Bool { !holders.isEmpty }

    func set(_ holds: Bool, for holder: UUID) {
        if holds { holders.insert(holder) } else { holders.remove(holder) }
    }
}

extension View {
    /// Keeps the layout as it is while this screen shows a sheet or a question.
    func holdsLayout(while isPresenting: Bool) -> some View {
        modifier(HoldsLayout(isPresenting: isPresenting))
    }
}

private struct HoldsLayout: ViewModifier {
    let isPresenting: Bool
    @Environment(LayoutHold.self) private var hold: LayoutHold?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresenting) { hold?.set(isPresenting, for: id) }
            .onAppear { hold?.set(isPresenting, for: id) }
            .onDisappear { hold?.set(false, for: id) }
    }
}

private struct WindowWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// Of the whole window, for what opens beside a row.
    var windowWidth: CGFloat {
        get { self[WindowWidthKey.self] }
        set { self[WindowWidthKey.self] = newValue }
    }
}
