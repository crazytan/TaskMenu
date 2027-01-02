import SwiftUI

/// The notes formatted, with checklist boxes that can be ticked.
struct MarkdownNotesView: View {
    let notes: String
    /// Gets the box's place in the notes.
    let toggleCheckbox: (Int) -> Void

    var body: some View {
        if notes.contains(where: { !$0.isWhitespace }) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(MarkdownText.blocks(in: notes)) { block in
                    row(block).padding(.leading, CGFloat(block.indentLevel) * 20)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("No notes").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func row(_ block: MarkdownText.Block) -> some View {
        let text = Text(block.text)
        switch block.kind {
        case .paragraph, .fence:
            text
        case .blank:
            Color.clear.frame(height: 6).accessibilityHidden(true)
        case .heading(let level):
            text.font(level == 1 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case .bullet:
            item(Text(verbatim: "\u{2022}").accessibilityHidden(true), text)
        case .ordered(let marker):
            item(Text(verbatim: marker).monospacedDigit(), text)
        case .task(let isChecked, let box):
            item(
                checkbox(isChecked, String(block.text.characters)) { toggleCheckbox(box.location) },
                text.strikethrough(isChecked).foregroundStyle(isChecked ? .secondary : .primary)
            )
        case .quote:
            text.foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
        case .rule:
            Divider().padding(.vertical, 4)
        case .code:
            text.font(.callout.monospaced())
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        }
    }

    private func item(_ marker: some View, _ text: some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            marker
            text
        }
    }

    // Not a button: a quick second tap on one is lost, see `TaskCheckbox`.
    private func checkbox(_ isChecked: Bool, _ title: String, toggle: @escaping () -> Void) -> some View {
        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
            .imageScale(.large)
            .foregroundStyle(isChecked ? Color.accentColor : .secondary)
            // Easier to hit than the box alone.
            .padding(.vertical, 6)
            .padding(.trailing, 6)
            .contentShape(.rect)
            .onTapGesture(perform: toggle)
            .accessibilityElement()
            .accessibilityLabel(isChecked ? "Mark \(title) not done" : "Mark \(title) done")
            .accessibilityAddTraits(.isButton)
            .accessibilityRemoveTraits([.isSelected, .isImage])
            .accessibilityAction(.default, toggle)
    }
}
