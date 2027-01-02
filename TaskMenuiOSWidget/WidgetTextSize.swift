import AppIntents
import SwiftUI

/// "Text Size" in Edit Widget. The first choice follows the device's own
/// setting, the others leave it aside.
enum WidgetTextSize: String, AppEnum {
    case device
    case small
    case medium
    case large
    case extraLarge

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Text Size"
    static let caseDisplayRepresentations: [WidgetTextSize: DisplayRepresentation] = [
        .device: "Same as Device",
        .small: "Small",
        .medium: "Medium",
        .large: "Large",
        .extraLarge: "Extra Large",
    ]

    /// The setting's default, also in `TaskListWidgetConfigurationIntent`.
    static let standard = WidgetTextSize.device

    /// Nil: the device's.
    var dynamicTypeSize: DynamicTypeSize? {
        switch self {
        case .device: nil
        case .small: .small
        case .medium: .large
        case .large: .xxLarge
        case .extraLarge: .accessibility1
        }
    }

    /// Above this the small widget has no room left for a task.
    static let largest = DynamicTypeSize.accessibility1
}

extension TaskListWidgetConfigurationIntent {
    /// Here and not beside the settings, because Xcode 26 can't read it in the
    /// same `#if os(iOS)` ("must have a compile-time static value").
    ///
    /// A view has its own order, so there the sort settings are left out.
    /// "view:" is `TaskWidgetSource.viewPrefix`, and must stay a literal:
    /// Xcode copies this rule into the extension when it builds, and the
    /// settings say "Unable to Load" without it (`TaskWidgetIntentMetadataTests`).
    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .oneOf, [.accessoryInline, .accessoryCircular, .accessoryRectangular]) {
            When(\.$show, identifier: .hasPrefix, "view:") {
                Summary("Show \(\.$show)")
            } otherwise: {
                Summary("Show \(\.$show)") {
                    \.$sortOrder
                    \.$sortReversed
                }
            }
        } otherwise: {
            When(\.$show, identifier: .hasPrefix, "view:") {
                Summary("Show \(\.$show)") {
                    \.$textSize
                }
            } otherwise: {
                Summary("Show \(\.$show)") {
                    \.$sortOrder
                    \.$sortReversed
                    \.$textSize
                }
            }
        }
    }
}

extension View {
    func textSize(_ size: WidgetTextSize) -> some View {
        modifier(TextSizeModifier(size: size))
    }

    /// The system font at `size` points for the usual text size, and in
    /// proportion for the others.
    func scaledFont(_ size: CGFloat, weight: Font.Weight = .regular) -> some View {
        modifier(ScaledFontModifier(size: size, weight: weight))
    }
}

private struct TextSizeModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var deviceSize
    let size: WidgetTextSize

    func body(content: Content) -> some View {
        content.dynamicTypeSize(min(size.dynamicTypeSize ?? deviceSize, WidgetTextSize.largest))
    }
}

private struct ScaledFontModifier: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}
