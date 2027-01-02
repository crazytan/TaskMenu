import AppIntents

extension TaskListWidgetConfigurationIntent {
    /// Which settings Edit Widget shows on the Mac. iOS has its own, in
    /// `TaskMenuiOSWidget/WidgetTextSize.swift`, because Xcode 26 can't read a
    /// `parameterSummary` with an `#if` ("must have a compile-time static
    /// value").
    ///
    /// A view has its own order, so the sort settings are there only when the
    /// widget shows a list. Second List is left out for the small sizes, not
    /// offered for `systemExtraLarge` alone: iPadOS 26.4 calls an Extra Large
    /// widget `systemLarge` in this rule, so the setting's name says which size
    /// it is for. "view:" and "list:" are `TaskWidgetSource`'s prefixes, and must
    /// stay literals: Xcode copies this rule into the extension when it builds,
    /// and the settings say "Unable to Load" without them
    /// (`TaskWidgetIntentMetadataTests`).
    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .oneOf, [.systemSmall, .systemMedium]) {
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
        } otherwise: {
            When(\.$show, identifier: .hasPrefix, "view:") {
                When(\.$second, identifier: .hasPrefix, "list:") {
                    Summary("Show \(\.$show)") {
                        \.$second
                        \.$sortOrder
                        \.$sortReversed
                        \.$textSize
                    }
                } otherwise: {
                    Summary("Show \(\.$show)") {
                        \.$second
                        \.$textSize
                    }
                }
            } otherwise: {
                Summary("Show \(\.$show)") {
                    \.$second
                    \.$sortOrder
                    \.$sortReversed
                    \.$textSize
                }
            }
        }
    }
}

/// One choice of the "Second List" menu: "None", or what the Show menu offers.
/// Its own type, because the default comes from an entity's query: Show starts
/// on a list, this starts on None.
struct TaskWidgetSecondSourceEntity: AppEntity {
    /// A `TaskWidgetSource.identifier`, or that of `none`.
    let id: String
    let title: String

    /// One list fills both columns. Not a `TaskWidgetSource` identifier.
    static let none = TaskWidgetSecondSourceEntity(id: "none", title: "None")

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Second View or List"
    static let defaultQuery = TaskWidgetSecondSourceEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    init(_ entry: TaskWidgetSourceCatalogEntry) {
        self.init(id: entry.id, title: entry.title)
    }
}

struct TaskWidgetSecondSourceEntityQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [TaskWidgetSecondSourceEntity.ID]) async throws -> [TaskWidgetSecondSourceEntity] {
        let sources = try await TaskWidgetSourceEntityQuery().entities(for: identifiers)
        return identifiers.compactMap { id in
            if id == TaskWidgetSecondSourceEntity.none.id { return TaskWidgetSecondSourceEntity.none }
            return sources.first { $0.id == id }.map { TaskWidgetSecondSourceEntity(id: $0.id, title: $0.title) }
        }
    }

    func suggestedEntities() async throws -> IntentItemCollection<TaskWidgetSecondSourceEntity> {
        IntentItemCollection(sections: [IntentItemSection(items: [IntentItem(TaskWidgetSecondSourceEntity.none)])]
            + TaskWidgetSourceEntityQuery().sections(of: TaskWidgetSecondSourceEntity.init))
    }

    func defaultResult() async -> TaskWidgetSecondSourceEntity? {
        TaskWidgetSecondSourceEntity.none
    }
}
