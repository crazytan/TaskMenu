import SwiftUI

/// The buttons above the keyboard while a row is typed in: date, deadline,
/// notes, indent and list.
struct EditBar: View {
    @Bindable var editor: TaskEditor
    let showsNotes: Bool
    let toggleNotes: () -> Void
    /// Nil where the task can be neither indented nor outdented.
    let indentation: Indentation?
    let listTitle: String?
    /// The lists it can go to; none keeps the list button off.
    let lists: [ListSection]
    let choose: (TaskList) -> Void

    struct Indentation {
        /// Outdent, for a subtask.
        let isOut: Bool
        let perform: () -> Void
    }

    var body: some View {
        HStack(spacing: 2) {
            DueDateMenu(date: $editor.dueDate) {
                pill(editor.dueDate.map { DateFormatting.shortString(from: $0) } ?? "Date", "calendar")
                    .fixedSize()
            }
            .accessibilityLabel("Date")
            .accessibilityValue(editor.dueDate.map { DateFormatting.relativeString(from: $0) } ?? "None")
            .layoutPriority(1)
            DueDateMenu(
                name: "Deadline", date: $editor.deadline,
                firstDate: TaskDetailDeadline.defaultDate(dueDate: editor.dueDate)
            ) {
                icon(editor.deadline == nil ? "flag" : "flag.fill", isOn: editor.deadline != nil)
            }
            .accessibilityLabel("Deadline")
            .accessibilityValue(editor.deadline.map { DateFormatting.relativeString(from: $0) } ?? "None")
            Button(action: toggleNotes) { icon("note.text", isOn: showsNotes || editor.hasNotes) }
                .accessibilityLabel("Notes")
            Button { indentation?.perform() } label: {
                icon(indentation?.isOut == true ? "decrease.indent" : "increase.indent", isOn: false)
            }
            .accessibilityLabel(indentation?.isOut == true ? "Outdent" : "Indent")
            .disabled(indentation == nil)
            .opacity(indentation == nil ? 0.35 : 1)
            Menu {
                ForEach(lists) { section in
                    Section(section.title ?? "") {
                        ForEach(section.lists) { list in Button(list.title) { choose(list) } }
                    }
                }
            } label: {
                pill(listTitle ?? "List", "list.bullet")
            }
            .accessibilityLabel("List")
            .accessibilityValue(listTitle ?? "")
            .disabled(lists.isEmpty)
            // Its name comes before the room around the icons.
            .layoutPriority(1)
        }
        .padding(5)
        .background(.background.secondary, in: .capsule)
        .overlay { Capsule().strokeBorder(.separator.opacity(0.5), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .frame(maxWidth: 640)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        // The bar keeps its size; the keyboard leaves no more room for it.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func pill(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(title).lineLimit(1)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(.quaternary, in: .capsule)
        .contentShape(.capsule)
    }

    private func icon(_ symbol: String, isOn: Bool) -> some View {
        Image(systemName: symbol)
            .font(.body)
            // The color itself: inside a button `.primary` is the tint.
            .foregroundStyle(isOn ? Color.accentColor : Color.primary)
            .frame(minWidth: 34, maxWidth: .infinity, minHeight: 38)
            .contentShape(.rect)
    }
}
