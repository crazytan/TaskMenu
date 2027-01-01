import SwiftUI

/// Whether the bar with search and New Task is out of the way: it goes when the
/// list is scrolled down and is back when it is scrolled up or is at its top.
struct BarShrink: Equatable {
    private(set) var isSmall = false
    /// The furthest the list got before it turned.
    private var turn: CGFloat?
    /// Less than this is a finger that rests, not a scroll.
    private static let slack: CGFloat = 12
    /// The list must be this far down before the bar goes: more than the bar's
    /// own room. Else the list would be at its top, or fit, without the bar,
    /// which would bring the bar back, and so on without end.
    private static let room: CGFloat = 80
    private var top: CGFloat?

    /// The list's own offsets: how far it is under the bar must not matter,
    /// since that changes with the bar.
    struct Position: Equatable {
        var offset: CGFloat
        /// The offset with the list at its top.
        var top: CGFloat
        /// The offset at the very end; not past `top` for a list that fits.
        var end: CGFloat
    }

    /// The end of the list comes up as the bar shrinks, and a list at its end
    /// then moves back by itself: only a finger brings the bar back.
    mutating func scroll(to position: Position, byFinger: Bool = true) {
        guard position.end > position.top, position.offset > position.top else {
            self = BarShrink()
            turn = position.top
            return
        }
        if let top, top != position.top {
            // The bar came or went, which is no scroll.
            self.top = position.top
            turn = position.offset
            return
        }
        top = position.top
        // The list bounces past its end, and the end moves as the bar changes
        // its size. Neither is a scroll.
        let offset = min(position.offset, position.end)
        let turn = min(self.turn ?? position.offset, position.end)
        if isSmall, !byFinger {
            self.turn = offset
            return
        }
        let distance = isSmall ? turn - offset : offset - turn
        if distance >= Self.slack, isSmall || offset - position.top > Self.room {
            isSmall.toggle()
            self.turn = offset
        } else {
            self.turn = isSmall ? max(turn, offset) : min(turn, offset)
        }
    }
}

/// On iPhone search is at the bottom from iOS 26 on, and New Task joins it
/// there. On iPad both are at the top.
@MainActor
enum BarStyle {
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// Before iOS 26 search is at the top of the list on iPhone too, where New
    /// Task keeps its strip at the bottom.
    static var floats: Bool { isPhone && shrinks }

    static var shrinks: Bool {
        if #available(iOS 26, *) { true } else { false }
    }

    /// The bar that goes while scrolling.
    static var placement: ToolbarPlacement { isPhone ? .bottomBar : .navigationBar }
}

extension View {
    /// Keeps `shrink` up to date with the scrolling of this list.
    @ViewBuilder
    func shrinksBar(_ shrink: Binding<BarShrink>) -> some View {
        if #available(iOS 26, *) {
            modifier(ShrinksBar(shrink: shrink))
        } else {
            self
        }
    }

    /// Liquid Glass, which blurs what is behind it.
    @ViewBuilder
    func frosted() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: .capsule)
        } else {
            background(.regularMaterial, in: .capsule)
        }
    }
}

@available(iOS 26, *)
private struct ShrinksBar: ViewModifier {
    @Binding var shrink: BarShrink
    @State private var hasFinger = false
    /// A bar that comes and goes is lost to someone who can't see it.
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var hasSwitchControl

    private var stays: Bool { hasVoiceOver || hasSwitchControl }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: BarShrink.Position.self) { geometry in
                let insets = geometry.contentInsets
                return BarShrink.Position(
                    offset: geometry.contentOffset.y,
                    top: -insets.top,
                    end: geometry.contentSize.height + insets.bottom - geometry.containerSize.height
                )
            } action: { _, position in
                guard !stays else { return }
                var next = shrink
                next.scroll(to: position, byFinger: hasFinger)
                // The system moves the iPad's bar itself; a second animation
                // has the list hop.
                let animates = next.isSmall != shrink.isSmall && BarStyle.isPhone
                withAnimation(animates ? .snappy : nil) { shrink = next }
            }
            .onScrollPhaseChange { _, phase in hasFinger = phase == .interacting }
            .onChange(of: stays) { if stays { shrink = BarShrink() } }
    }
}

/// What the bar shrinks to on iPhone.
struct SmallBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) { content }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .fontWeight(.semibold)
            .padding(.horizontal, 4)
            .frame(height: 40)
            .frosted()
            // Into the room the system leaves above the home indicator.
            .padding(.bottom, -10)
            .transition(.scale(scale: 0.8).combined(with: .opacity))
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

struct SmallBarButton: View {
    let title: String
    let symbol: String
    var showsTitle = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                if showsTitle { Text(title).font(.subheadline.weight(.semibold)) }
            }
            .padding(.horizontal, showsTitle ? 10 : 0)
            .frame(minWidth: 52, minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel(title)
    }
}
