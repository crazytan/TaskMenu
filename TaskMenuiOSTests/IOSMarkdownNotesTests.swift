import XCTest
@testable import TaskMenu

/// Markdown notes on iPhone and iPad: the formatted text, the preview, the
/// field with its format buttons, and ticking a box.
@MainActor
final class IOSMarkdownNotesTests: XCTestCase {
    private func strings(_ blocks: [MarkdownText.Block]) -> [String] { blocks.map { String($0.text.characters) } }

    private func intent(of word: String, in text: AttributedString) throws -> InlinePresentationIntent? {
        let range = try XCTUnwrap(text.range(of: word))
        return text[range].inlinePresentationIntent
    }

    // MARK: - Formatted notes

    func testBlocksHideTheMarkersAndKeepTheOrder() {
        let blocks = MarkdownText.blocks(in: "# Agenda\n\n\nPlain\n- one\n  2. two\n> said\n---")
        XCTAssertEqual(
            blocks.map(\.kind),
            [.heading(level: 1), .blank, .paragraph, .bullet, .ordered(marker: "2."), .quote, .rule]
        )
        XCTAssertEqual(Array(strings(blocks).prefix(6)), ["Agenda", "", "Plain", "one", "two", "said"])
        XCTAssertEqual(blocks[4].indentLevel, 1)
    }

    func testEachFencedBlockIsOneBlockOfCode() {
        let blocks = MarkdownText.blocks(in: "```\n**a**\n\nb\n```\n```\nc\n```")
        XCTAssertEqual(blocks.map(\.kind), [.code, .code])
        XCTAssertEqual(strings(blocks), ["**a**\n\nb", "c"])
    }

    func testStylesAddUpAndLinksOpen() throws {
        let text = try XCTUnwrap(MarkdownText.blocks(
            in: "**bold _both_** ~~gone~~ `code` [doc](https://example.com/a) www.example.com 🎉 _end_"
        ).first).text
        XCTAssertEqual(String(text.characters), "bold both gone code doc www.example.com 🎉 end")
        XCTAssertEqual(try intent(of: "bold", in: text), .stronglyEmphasized)
        XCTAssertEqual(try intent(of: "both", in: text), [.stronglyEmphasized, .emphasized])
        XCTAssertEqual(try intent(of: "gone", in: text), .strikethrough)
        XCTAssertEqual(try intent(of: "code", in: text), .code)
        XCTAssertEqual(try intent(of: "end", in: text), .emphasized)
        XCTAssertEqual(text[try XCTUnwrap(text.range(of: "doc"))].link, URL(string: "https://example.com/a"))
        XCTAssertEqual(text[try XCTUnwrap(text.range(of: "www.example.com"))].link?.host(), "www.example.com")
    }

    func testUnsafeAndAppLinksStayText() throws {
        let text = try XCTUnwrap(MarkdownText.blocks(in: "[run](javascript:alert) slack://open").first).text
        XCTAssertTrue(text.runs.allSatisfy { $0.link == nil })
    }

    func testCodeInsideALinkAddressDoesNotCrash() {
        let line = "[a](https://x.com/`b`)"
        XCTAssertEqual(strings(MarkdownText.blocks(in: line)), ["[a](https://x.com/b)"])
        XCTAssertNotNil(MarkdownText.preview(of: line))
    }

    /// Both styles hide the same markers.
    func testBoldAndItalicAtOnce() throws {
        let text = try XCTUnwrap(MarkdownText.blocks(in: "***both***").first).text
        XCTAssertEqual(String(text.characters), "both")
        XCTAssertEqual(try intent(of: "both", in: text), [.stronglyEmphasized, .emphasized])
    }

    // MARK: - Preview

    func testPreviewFollowsTheMacsRules() throws {
        let preview = try XCTUnwrap(MarkdownText.preview(
            of: "# Agenda\n**Owner:**   Sam\n- [x] Draft\n- [ ] Check\nSpec: [doc](https://example.com)\nmore"
        ))
        XCTAssertEqual(String(preview.characters), "Agenda · Owner: Sam · ✓ 1/2 done · Spec: doc more")
        XCTAssertEqual(try intent(of: "Agenda", in: preview), .stronglyEmphasized)
        XCTAssertTrue(preview.runs.allSatisfy { $0.link == nil }, "a tap opens the task")
        XCTAssertNil(MarkdownText.preview(of: "---\n\n"))
    }

    // MARK: - Field

    private func makeField(_ text: String, markdown: Bool = true) -> (NotesTextView, () -> String?) {
        let field = NotesTextView()
        var typed: String?
        field.onChange = { typed = $0 }
        field.formatsMarkdown = markdown
        field.show(text)
        return (field, { typed })
    }

    func testFormatButtonChangesTheSelectionAndReportsIt() {
        let (field, typed) = makeField("make 🎉 bold")
        field.selectedRange = (field.text as NSString).range(of: "bold")
        field.applyFormat(.bold)
        XCTAssertEqual(field.text, "make 🎉 **bold**")
        XCTAssertEqual(typed(), field.text)
        XCTAssertEqual((field.text as NSString).substring(with: field.selectedRange), "bold")
        field.applyFormat(.bold)
        XCTAssertEqual(typed(), "make 🎉 bold")
    }

    func testAWholeLineTurnsBoldWithoutItsLineBreak() {
        let (field, typed) = makeField("one\ntwo")
        field.selectedRange = NSRange(location: 0, length: 4)
        field.applyFormat(.bold)
        XCTAssertEqual(typed(), "**one**\ntwo")
        XCTAssertEqual((field.text as NSString).substring(with: field.selectedRange), "one")
    }

    /// Notes written on Windows end their lines with two characters.
    func testFormatButtonsInNotesWithWindowsLineEndings() {
        let (field, typed) = makeField("Milk\r\nEggs\r\nBread")
        field.selectedRange = NSRange(location: 7, length: 0)
        field.applyFormat(.line(.checklist))
        XCTAssertEqual(typed(), "Milk\r\n- [ ] Eggs\r\nBread")
        field.selectedRange = NSRange(location: 16, length: 0)
        XCTAssertTrue(field.textView(field, shouldChangeTextIn: field.selectedRange, replacementText: "\n"))
        field.insertText("\n")
        XCTAssertEqual(typed(), "Milk\r\n- [ ] Eggs\n- [ ] \r\nBread")
        XCTAssertFalse(field.textView(field, shouldChangeTextIn: field.selectedRange, replacementText: "\n"))
        XCTAssertEqual(typed(), "Milk\r\n- [ ] Eggs\n\r\nBread", "Return on the empty item ends the list")
    }

    func testReturnContinuesAListOnlyInMarkdown() {
        let end = NSRange(location: 9, length: 0)
        let (field, typed) = makeField("- [x] one")
        field.selectedRange = end
        // The keyboard adds the new line itself: it must know that one started.
        XCTAssertTrue(field.textView(field, shouldChangeTextIn: end, replacementText: "\n"))
        field.insertText("\n")
        XCTAssertEqual(typed(), "- [x] one\n- [ ] ")
        XCTAssertEqual(field.selectedRange, NSRange(location: 16, length: 0))

        // Return on the empty item ends the list.
        XCTAssertFalse(field.textView(field, shouldChangeTextIn: field.selectedRange, replacementText: "\n"))
        XCTAssertEqual(typed(), "- [x] one\n")
        XCTAssertTrue(field.textView(field, shouldChangeTextIn: end, replacementText: "a"))

        let (plain, _) = makeField("- [x] one", markdown: false)
        XCTAssertTrue(plain.textView(plain, shouldChangeTextIn: end, replacementText: "\n"))
        XCTAssertNil(plain.inputAccessoryView)
    }

    func testTheChecklistButtonShowsWhereTheCursorIs() throws {
        let (field, _) = makeField("Intro\n- [ ] one")
        let bar = try XCTUnwrap(field.inputAccessoryView?.subviews.compactMap { $0 as? UIStackView }.first)
        let button = try XCTUnwrap(bar.arrangedSubviews.first { $0.accessibilityLabel == "Checklist" } as? UIButton)
        field.selectedRange = NSRange(location: 15, length: 0)
        field.textViewDidChangeSelection(field)
        XCTAssertTrue(button.isSelected)
        field.selectedRange = NSRange(location: 2, length: 0)
        field.textViewDidChangeSelection(field)
        XCTAssertFalse(button.isSelected)
        field.show("- [ ] one\n")
        field.selectedRange = NSRange(location: 10, length: 0)
        field.textViewDidChangeSelection(field)
        XCTAssertFalse(button.isSelected, "the new line is empty")
    }

    func testReturnWhileComposingBelongsToTheKeyboard() {
        let (field, _) = makeField("- one ")
        field.selectedRange = NSRange(location: 6, length: 0)
        field.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertTrue(field.textView(field, shouldChangeTextIn: field.selectedRange, replacementText: "\n"))
        field.applyFormat(.line(.bullet))
        XCTAssertNil(field.markedTextRange)
        XCTAssertEqual(field.text, "one にほん")
    }

    // MARK: - Ticking a box

    func testTickingABoxSavesTheNotesAndNothingElse() async throws {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true))
        await state.loadTaskLists()
        let task = try XCTUnwrap(state.tasks(in: "seeded-list").first { $0.id == "markdown-task" })
        let notes = try XCTUnwrap(task.notes)
        let editor = TaskEditor(task: task, listID: "seeded-list")
        let box = (notes as NSString).range(of: "[ ] Check").location

        editor.toggleCheckbox(at: box, in: state)
        let saved = try XCTUnwrap(state.tasks(in: "seeded-list").first { $0.id == "markdown-task" })
        XCTAssertEqual(saved.notes, notes.replacingOccurrences(of: "[ ] Check", with: "[x] Check"))
        XCTAssertEqual(saved.title, task.title)

        editor.toggleCheckbox(at: 0, in: state)
        XCTAssertEqual(editor.notes, saved.notes, "no box there")
    }
}
