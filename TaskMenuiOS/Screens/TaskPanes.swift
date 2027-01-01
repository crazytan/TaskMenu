import SwiftUI

/// The task list on iPad, or two side by side with a divider between them that
/// can be dragged.
struct TaskPanes<First: View, Second: View>: View {
    let showsSecond: Bool
    /// The part of the first pane beside the list that is not the list's.
    var sidebarWidth: CGFloat = 0
    @ViewBuilder let first: First
    @ViewBuilder let second: Second
    @AppStorage("listPaneShare") private var share = 0.5
    @State private var shareAtDragStart: CGFloat?
    /// Ends also when the system interrupts the drag, unlike `onEnded`.
    @GestureState private var isDragging = false
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        GeometryReader { proxy in
            let split = PaneSplit(
                length: proxy.size.width - sidebarWidth,
                minFirst: PaneSplit.minListWidth, minSecond: PaneSplit.minListWidth
            )
            HStack(spacing: 0) {
                first.frame(width: showsSecond ? split.firstLength(share) + sidebarWidth : nil)
                if showsSecond {
                    divider(split)
                    second.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    /// A thin line with a handle; the area that takes the drag is wider.
    private func divider(_ split: PaneSplit) -> some View {
        Rectangle()
            .fill(Color(.separator))
            .frame(width: 1)
            .overlay {
                Capsule()
                    .fill(shareAtDragStart == nil ? Color(.tertiaryLabel) : Color.accentColor)
                    .frame(width: 5, height: 40)
            }
            .overlay {
                Color.clear
                    .frame(width: 24)
                    .contentShape(.rect)
                    .hoverEffect()
                    .gesture(drag(split))
                    .onTapGesture(count: 2) { withAnimation { share = 0.5 } }
            }
            .onChange(of: isDragging) { _, isDragging in if !isDragging { shareAtDragStart = nil } }
            .zIndex(1)
            .accessibilityElement()
            .accessibilityLabel("Divider")
            .accessibilityValue("First list \(Int((split.clamped(share) * 100).rounded())) percent")
            .accessibilityAction(named: "Reset") { share = 0.5 }
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 0.05 : -0.05
                share = split.clamped(split.clamped(share) + step)
            }
    }

    private func drag(_ split: PaneSplit) -> some Gesture {
        // Global: the divider itself moves with the finger.
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = shareAtDragStart ?? split.clamped(share)
                shareAtDragStart = start
                let distance = value.translation.width * (layoutDirection == .rightToLeft ? -1 : 1)
                share = split.share(from: start, draggedBy: distance)
            }
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
    }
}
