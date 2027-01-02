import AppIntents

extension TaskListWidgetConfigurationIntent {
    /// Which settings Edit Widget shows on the Mac. iOS has its own, in
    /// `TaskMenuiOSWidget/WidgetTextSize.swift`, because Xcode 26 can't read a
    /// `parameterSummary` with an `#if` ("must have a compile-time static
    /// value").
    ///
    /// A view has its own order, so there the sort settings are left out.
    /// "view:" is `TaskWidgetSource.viewPrefix`, and must stay a literal:
    /// Xcode copies this rule into the extension when it builds, and the
    /// settings say "Unable to Load" without it (`TaskWidgetIntentMetadataTests`).
    static var parameterSummary: some ParameterSummary {
        When(\.$show, identifier: .hasPrefix, "view:") {
            Summary("Show \(\.$show)")
        } otherwise: {
            Summary("Show \(\.$show)") {
                \.$sortOrder
                \.$sortReversed
            }
        }
    }
}
