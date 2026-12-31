import AppKit
import XCTest
@testable import TaskMenu

/// Markdown in task notes (#42): the line and inline parser, the editing
/// transforms behind the formatting buttons, the View-mode rendering and
/// list preview, and the editor's View / Edit switch.
@MainActor
final class MarkdownNotesTests: XCTestCase {
    // MARK: - Lines

    func testClassifiesEachKindOfLine() {
        let source = """
        # Agenda
        Plain text
        - item
          * nested
        3) third
        - [ ] open
        - [x] done
        > quoted
        ---

        ```
        let x = 1
        ```
        """
        let kinds = MarkdownNotesParser.lines(in: source).map(\.kind)
        XCTAssertEqual(kinds.count, 13)
        XCTAssertEqual(kinds[0], .heading(level: 1))
        XCTAssertEqual(kinds[1], .paragraph)
        XCTAssertEqual(kinds[2], .bullet)
        XCTAssertEqual(kinds[3], .bullet)
        XCTAssertEqual(kinds[4], .ordered(marker: "3)"))
        guard case .task(false, _) = kinds[5], case .task(true, _) = kinds[6] else {
            return XCTFail("checklist items not found: \(kinds[5]), \(kinds[6])")
        }
        XCTAssertEqual(kinds[7], .quote)
        XCTAssertEqual(kinds[8], .rule)
        XCTAssertEqual(kinds[9], .blank)
        XCTAssertEqual(kinds[10], .fence)
        XCTAssertEqual(kinds[11], .code, "lines inside a fence are code, not Markdown")
        XCTAssertEqual(kinds[12], .fence)
        XCTAssertEqual(MarkdownNotesParser.lines(in: source)[3].indentLevel, 1)
    }

    func testHeadingNeedsASpaceAndListMarkersInsideFencesStayCode() {
        let kinds = MarkdownNotesParser.lines(in: "#tag\n```\n- not a list\n```").map(\.kind)
        XCTAssertEqual(kinds, [.paragraph, .fence, .code, .fence])
    }

    func testChecklistBoxRangePointsAtTheBrackets() throws {
        let source = "Intro\n  - [x] Ship it"
        let line = try XCTUnwrap(MarkdownNotesParser.lines(in: source).last)
        guard case .task(let isChecked, let box) = line.kind else { return XCTFail("not a checklist item") }
        XCTAssertTrue(isChecked)
        XCTAssertEqual((source as NSString).substring(with: box), "[x]")
        XCTAssertEqual((source as NSString).substring(with: line.contentRange), "Ship it")
    }

    // MARK: - Inline

    private func spans(_ text: String) -> [MarkdownInlineSpan] {
        MarkdownNotesParser.inlineSpans(in: text as NSString, range: NSRange(location: 0, length: (text as NSString).length))
    }

    func testFindsInlineStyles() {
        let kinds = spans("**b** _i_ *i* ~~s~~ `c` [l](https://example.com)").map(\.kind)
        XCTAssertEqual(kinds, [.bold, .italic, .italic, .strikethrough, .code, .link(URL(string: "https://example.com")!)])
    }

    func testCodeSpansAreLiteral() {
        XCTAssertEqual(spans("`**not bold**`").map(\.kind), [.code])
    }

    func testSnakeCaseAndLoneStarsAreNotItalic() {
        XCTAssertTrue(spans("rename some_file_name and 2 * 3 * 4").isEmpty)
    }

    func testLinksOnlyOpenWebAndMailTargets() {
        XCTAssertTrue(spans("[run](javascript:alert(1)) [file](file:///etc/hosts)").isEmpty)
        XCTAssertEqual(spans("[site](www.example.com)").map(\.kind), [.link(URL(string: "https://www.example.com")!)])
        XCTAssertEqual(spans("<mailto:a@example.com>").map(\.kind), [.link(URL(string: "mailto:a@example.com")!)])
    }

    func testRangesAreUTF16AroundEmojiAndAccents() {
        let text = "🎉 **déjà vu**"
        let bold = spans(text).first
        XCTAssertEqual(bold?.kind, .bold)
        XCTAssertEqual(bold.map { (text as NSString).substring(with: $0.range) }, "**déjà vu**")
    }

    // MARK: - Rendering

    func testRenderHidesMarkersAndStylesText() throws {
        let rendered = MarkdownNotesRenderer.render(
            "# Agenda\n**Owner:** Sam, due _Friday_\nSpec: [launch doc](https://example.com/launch)",
            font: .systemFont(ofSize: 13),
            color: .labelColor
        )
        XCTAssertEqual(rendered.string, "Agenda\nOwner: Sam, due Friday\nSpec: launch doc")

        let ownerFont = try XCTUnwrap(rendered.attribute(.font, at: 8, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(ownerFont.fontDescriptor.symbolicTraits.contains(.bold))
        let fridayStart = (rendered.string as NSString).range(of: "Friday").location
        let fridayFont = try XCTUnwrap(rendered.attribute(.font, at: fridayStart, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(fridayFont.fontDescriptor.symbolicTraits.contains(.italic))
        let linkStart = (rendered.string as NSString).range(of: "launch doc").location
        XCTAssertEqual(rendered.attribute(.link, at: linkStart, effectiveRange: nil) as? URL, URL(string: "https://example.com/launch"))
    }

    /// The code background must follow light and dark mode while the notes
    /// stay on screen, not keep the look they were rendered in.
    func testCodeBackgroundFollowsTheAppearanceItIsDrawnIn() throws {
        for source in ["`code`", "```\ncode\n```"] {
            let rendered = MarkdownNotesRenderer.render(source, font: .systemFont(ofSize: 13), color: .labelColor)
            let background = try XCTUnwrap(rendered.attribute(.backgroundColor, at: 0, effectiveRange: nil) as? NSColor)
            func white(in name: NSAppearance.Name) throws -> CGFloat {
                var resolved: NSColor?
                try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                    resolved = background.usingColorSpace(.sRGB)
                }
                return try XCTUnwrap(resolved).redComponent
            }
            XCTAssertLessThan(try white(in: .aqua), 0.5, source)
            XCTAssertGreaterThan(try white(in: .darkAqua), 0.5, source)
        }
    }

    func testRenderedChecklistBoxesLinkBackToTheirSource() throws {
        let source = "- [ ] Check build\n- [x] Draft notes"
        let rendered = MarkdownNotesRenderer.render(source, font: .systemFont(ofSize: 13), color: .labelColor)
        XCTAssertEqual(rendered.string, "\u{2610}\tCheck build\n\u{2611}\tDraft notes")

        let firstBox = try XCTUnwrap(rendered.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertEqual(MarkdownNotesRenderer.checkboxLocation(from: firstBox), 2)
        let secondStart = (rendered.string as NSString).range(of: "\u{2611}").location
        let secondBox = try XCTUnwrap(rendered.attribute(.link, at: secondStart, effectiveRange: nil))
        XCTAssertEqual(MarkdownNotesRenderer.checkboxLocation(from: secondBox), (source as NSString).range(of: "[x]").location)
        XCTAssertNotNil(
            rendered.attribute(.strikethroughStyle, at: secondStart + 2, effectiveRange: nil),
            "done items are struck through"
        )
    }

    func testCheckboxLocationIgnoresOtherLinks() {
        XCTAssertNil(MarkdownNotesRenderer.checkboxLocation(from: URL(string: "https://example.com")!))
        XCTAssertEqual(MarkdownNotesRenderer.checkboxLocation(from: "taskmenu-checkbox:12"), 12)
    }

    /// Without an explicit font the ticked and empty boxes come from two
    /// different fallback fonts and draw at different sizes.
    func testTickedAndEmptyBoxesDrawAtTheSameSize() throws {
        let rendered = MarkdownNotesRenderer.render("- [ ] a\n- [x] b", font: .systemFont(ofSize: 13), color: .labelColor)
        func boxSize(_ box: String) throws -> CGSize {
            let location = (rendered.string as NSString).range(of: box).location
            let font = try XCTUnwrap(rendered.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
            let drawn = CTFontCreateForString(font, box as CFString, CFRange(location: 0, length: 1))
            var characters = Array(box.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            XCTAssertTrue(CTFontGetGlyphsForCharacters(drawn, &characters, &glyphs, characters.count))
            return CTFontGetBoundingRectsForGlyphs(drawn, .default, glyphs, nil, glyphs.count).size
        }
        let empty = try boxSize("\u{2610}")
        let ticked = try boxSize("\u{2611}")
        XCTAssertEqual(empty.width, ticked.width, accuracy: 0.2)
        XCTAssertEqual(empty.height, ticked.height, accuracy: 0.2)
    }

    func testBareLinksStayClickableInTheRenderedView() {
        let rendered = MarkdownNotesRenderer.render("See https://example.com/a", font: .systemFont(ofSize: 13), color: .labelColor)
        XCTAssertEqual(rendered.attribute(.link, at: 4, effectiveRange: nil) as? URL, URL(string: "https://example.com/a"))
    }

    // MARK: - Preview

    func testPreviewDropsMarkersAndSumsUpChecklists() throws {
        let preview = try XCTUnwrap(MarkdownNotesRenderer.preview(
            "# Agenda\n**Owner:** Sam\n- [x] Draft\n- [ ] Check\n- [ ] Ask",
            font: .systemFont(ofSize: 11.5),
            color: .secondaryLabelColor
        ))
        XCTAssertEqual(preview.string, "Agenda \u{00B7} Owner: Sam \u{00B7} \u{2713} 1/3 done")
    }

    func testPreviewShowsChecklistProgressWhereTheChecklistStarts() throws {
        let preview = try XCTUnwrap(MarkdownNotesRenderer.preview(
            "# Agenda\n- [x] Draft\n- [ ] Check\nSpec: doc\n- [ ] Ask",
            font: .systemFont(ofSize: 11.5),
            color: .secondaryLabelColor
        ))
        XCTAssertEqual(preview.string, "Agenda \u{00B7} \u{2713} 1/3 done \u{00B7} Spec: doc")
    }

    func testPreviewOfPlainNotesMatchesTheCollapsedPreview() throws {
        let notes = "Photos\n\nForm   and\tID"
        let preview = try XCTUnwrap(MarkdownNotesRenderer.preview(notes, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor))
        XCTAssertEqual(preview.string, "Photos Form and ID")
    }

    func testPreviewIsNilWhenNothingShows() {
        XCTAssertNil(MarkdownNotesRenderer.preview("---\n\n", font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor))
    }

    // MARK: - Editing transforms

    private func apply(_ edit: MarkdownTextEdit, to text: String) -> (String, String) {
        let result = edit.applied(to: text)
        return (result, (result as NSString).substring(with: edit.selection))
    }

    func testBoldWrapsAndUnwrapsTheSelection() {
        let wrapped = MarkdownEditing.toggleWrap("**", in: "make bold now", selection: NSRange(location: 5, length: 4))
        let (text, selected) = apply(wrapped, to: "make bold now")
        XCTAssertEqual(text, "make **bold** now")
        XCTAssertEqual(selected, "bold")

        let unwrapped = MarkdownEditing.toggleWrap("**", in: text, selection: wrapped.selection)
        XCTAssertEqual(apply(unwrapped, to: text).0, "make bold now")
    }

    func testWrapWithNothingSelectedPutsTheCursorInside() {
        let edit = MarkdownEditing.toggleWrap("_", in: "ab", selection: NSRange(location: 1, length: 0))
        XCTAssertEqual(edit.applied(to: "ab"), "a__b")
        XCTAssertEqual(edit.selection, NSRange(location: 2, length: 0))
    }

    func testLinkSelectsTheAddressPlaceholder() {
        let edit = MarkdownEditing.insertLink(in: "see doc", selection: NSRange(location: 4, length: 3))
        let (text, selected) = apply(edit, to: "see doc")
        XCTAssertEqual(text, "see [doc](https://)")
        XCTAssertEqual(selected, "https://")
    }

    func testChecklistButtonTogglesEveryTouchedLine() {
        let text = "Milk\nEggs\nBread"
        let edit = MarkdownEditing.toggleLinePrefix(.checklist, in: text, selection: NSRange(location: 0, length: 7))
        let on = edit.applied(to: text)
        XCTAssertEqual(on, "- [ ] Milk\n- [ ] Eggs\nBread")

        let off = MarkdownEditing.toggleLinePrefix(.checklist, in: on, selection: NSRange(location: 0, length: 12))
        XCTAssertEqual(off.applied(to: on), "Milk\nEggs\nBread")
    }

    func testLinePrefixReplacesAnotherListMarker() {
        let text = "- item"
        let edit = MarkdownEditing.toggleLinePrefix(.numbered, in: text, selection: NSRange(location: 3, length: 0))
        XCTAssertEqual(edit.applied(to: text), "1. item")
        XCTAssertEqual(edit.selection, NSRange(location: 4, length: 0), "the cursor stays on the same letter")
    }

    func testReturnContinuesListsAndEndsThemOnAnEmptyItem() throws {
        let text = "- [x] one"
        let next = try XCTUnwrap(MarkdownEditing.continueList(in: text, selection: NSRange(location: 9, length: 0)))
        let continued = next.applied(to: text)
        XCTAssertEqual(continued, "- [x] one\n- [ ] ")

        let end = try XCTUnwrap(MarkdownEditing.continueList(in: continued, selection: next.selection))
        XCTAssertEqual(end.applied(to: continued), "- [x] one\n")

        let numbered = "9. nine"
        let ten = try XCTUnwrap(MarkdownEditing.continueList(in: numbered, selection: NSRange(location: 7, length: 0)))
        XCTAssertEqual(ten.applied(to: numbered), "9. nine\n10. ")

        XCTAssertNil(MarkdownEditing.continueList(in: "plain", selection: NSRange(location: 5, length: 0)))
    }

    func testToggleCheckboxOnlyTouchesARealBox() {
        let text = "- [ ] a\nnot [ ] a box"
        XCTAssertEqual(MarkdownEditing.toggleCheckbox(in: text, boxLocation: 2), "- [x] a\nnot [ ] a box")
        XCTAssertNil(MarkdownEditing.toggleCheckbox(in: text, boxLocation: (text as NSString).range(of: "not [").location + 4))
    }

    // MARK: - Links and markers that must stay intact

    private func rendered(_ source: String) -> NSAttributedString {
        MarkdownNotesRenderer.render(source, font: .systemFont(ofSize: 13), color: .labelColor)
    }

    private func preview(_ source: String) -> String? {
        MarkdownNotesRenderer.preview(source, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor)?.string
    }

    private func links(in string: NSAttributedString) -> [String] {
        var links: [String] = []
        string.enumerateAttribute(.link, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let url = value as? URL { links.append(url.absoluteString) }
        }
        return links
    }

    /// Overlapping markers were deleted twice, which crashed or ate text.
    func testCodeInsideALinkTargetNeitherCrashesNorLosesText() {
        for source in ["[a](https://example.com/`b`)", "[a](https://example.com/`b`) keep this text"] {
            let expected = source.replacingOccurrences(of: "`", with: "")
            XCTAssertEqual(rendered(source).string, expected)
            XCTAssertEqual(preview(source), expected)
        }
        XCTAssertEqual(rendered("<https://example.com/`b`> after").string, "<https://example.com/b> after")
        XCTAssertEqual(rendered("[`code`](https://example.com) after").string, "code after")
    }

    /// Whatever is typed, hiding markers must not go out of bounds.
    func testNoMixOfMarkersCrashes() {
        let pieces = ["*", "**", "***", "_", "__", "~~", "`", "``", "[a](", ")", "<https://a.b/", ">", "[", "](www.a.b)", "x", " ", "🎉"]
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            let source = (0..<12).compactMap { _ in pieces.randomElement(using: &generator) }.joined()
            let text = source as NSString
            for span in spans(source) {
                for marker in span.markerRanges {
                    XCTAssertLessThanOrEqual(NSMaxRange(marker), text.length, source)
                }
            }
            _ = rendered(source)
            _ = preview(source)
        }
    }

    func testAddressesKeepTheirUnderscoresAndStars() {
        for address in [
            "https://example.com/my__file__name.txt",
            "https://docs.google.com/document/d/1a__b-c__d/edit",
            "https://example.com/_next_/a",
            "https://example.com/a*b*c~~d~~e",
            "https://example.com/wiki/A_(b__c__d)",
        ] {
            let text = rendered("See \(address) and **this**")
            XCTAssertEqual(text.string, "See \(address) and this")
            XCTAssertEqual(links(in: text), [address])
        }
        XCTAssertEqual(rendered("Ask first__last__x@example.com").string, "Ask first__last__x@example.com")
    }

    func testEmphasisStillWrapsAnAddress() {
        for source in ["**https://example.com/a**", "_https://example.com/a_", "~~https://example.com/a~~"] {
            let text = rendered(source)
            XCTAssertEqual(text.string, "https://example.com/a")
            XCTAssertEqual(links(in: text), ["https://example.com/a"])
        }
        XCTAssertEqual(rendered("things:**now**").string, "things:now")
    }

    func testUnderscoresInsideAWordAreNotBold() {
        XCTAssertTrue(spans("foo__bar__baz").isEmpty)
        XCTAssertEqual(spans("a __b__ c").map(\.kind), [.bold])
    }

    func testBoldAndItalicTogether() {
        XCTAssertEqual(spans("***both***").map(\.kind), [.bold, .italic])
        XCTAssertEqual(rendered("***both*** and **bold *nested***").string, "both and bold nested")
    }

    func testLinkTargetsMayHoldParentheses() {
        let text = rendered("[wiki](https://en.wikipedia.org/wiki/Foo_(bar)) (see [b](https://example.com))")
        XCTAssertEqual(text.string, "wiki (see b)")
        XCTAssertEqual(links(in: text), ["https://en.wikipedia.org/wiki/Foo_(bar)", "https://example.com"])
    }

    func testImagesStayAsTyped() {
        let source = "![alt](https://example.com/a__b__c.png)"
        XCTAssertEqual(rendered(source).string, source)
    }

    func testAOneLineFenceIsCodeAndHidesNothing() {
        let source = "```npm install```\nThen **run** it"
        XCTAssertEqual(MarkdownNotesParser.lines(in: source).map(\.kind), [.paragraph, .paragraph])
        XCTAssertEqual(rendered(source).string, "npm install\nThen run it")
        XCTAssertEqual(preview(source), "npm install Then run it")
    }

    func testOnlyTheSameMarkerClosesAFence() {
        let kinds = MarkdownNotesParser.lines(in: "````swift\n~~~\n```\nx\n````\ntext\n~~~\n```\n~~~").map(\.kind)
        XCTAssertEqual(kinds, [.fence, .code, .code, .code, .fence, .paragraph, .fence, .code, .fence])
    }

    func testCodeLinesArePreviewedAsTyped() {
        XCTAssertEqual(preview("```\nfoo __init__\n```"), "foo __init__")
    }

    func testPreviewOfALongNoteStopsAtTheLimitButCountsTheWholeChecklist() throws {
        let limit = taskNotesPreviewCharacterLimit
        for unit in ["word ", "**b** ", "**a ", "*a ", "`a ", "[a", "🎉"] {
            let text = try XCTUnwrap(preview(String(repeating: unit, count: 8190 / unit.utf16.count)))
            XCTAssertLessThanOrEqual(text.utf16.count, limit, unit)
            XCTAssertGreaterThan(text.utf16.count, limit / 2, unit)
        }
        let checklist = "- [x] first\n" + String(repeating: "- [ ] more\n", count: 700)
        XCTAssertEqual(preview(checklist), "\u{2713} 1/701 done")
        XCTAssertEqual(preview(String(repeating: " ", count: 5000) + "late"), "late")
    }

    // MARK: - Editor

    private func makeEditor(notes: String?, markdown: Bool = true) -> (AppState, TaskDetailAppKitViewController) {
        let suiteName = "dev.crazytan.TaskMenu.tests.markdownnotes.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        let state = AppState(api: FakeTasksAPI(), userDefaults: userDefaults)
        state.markdownNotesEnabled = markdown
        state.isSignedIn = true
        state.selectedListId = "list"
        let task = TaskItem(
            id: "t1", title: "Launch", notes: notes, status: .needsAction,
            due: nil, selfLink: nil, parent: nil, position: "1", updated: nil
        )
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view
        return (state, controller)
    }

    func testNotesOpenInViewWhenPresentAndEditWhenEmpty() {
        let (_, withNotes) = makeEditor(notes: "**Hi**")
        XCTAssertEqual(withNotes.notesMode, .view)
        XCTAssertEqual(withNotes.notesTextView.string, "Hi")
        XCTAssertFalse(withNotes.notesTextView.isEditable)
        XCTAssertEqual(withNotes.formatButtons?.isHidden, true)

        let (_, empty) = makeEditor(notes: nil)
        XCTAssertEqual(empty.notesMode, .edit)
        XCTAssertTrue(empty.notesTextView.isEditable)
        XCTAssertEqual(empty.formatButtons?.isHidden, false)
    }

    func testSwitchingToEditShowsTheRawText() {
        let (_, editor) = makeEditor(notes: "**Hi**")
        editor.setNotesMode(.edit, focus: false)
        XCTAssertEqual(editor.notesTextView.string, "**Hi**")
        XCTAssertTrue(editor.notesTextView.isEditable)
        XCTAssertEqual(editor.notesModeControl?.selectedSegment, 1)
    }

    func testWithoutMarkdownTheEditorIsUnchanged() {
        let (_, editor) = makeEditor(notes: "**Hi**", markdown: false)
        XCTAssertEqual(editor.notesMode, .edit)
        XCTAssertEqual(editor.notesTextView.string, "**Hi**")
        XCTAssertNil(editor.notesModeControl)
        XCTAssertNil(editor.formatButtons)
    }

    func testFormatButtonAppliesToTheEditText() {
        let (_, editor) = makeEditor(notes: "word")
        editor.setNotesMode(.edit, focus: false)
        editor.notesTextView.setSelectedRange(NSRange(location: 0, length: 4))
        editor.applyNotesFormat(.bold)
        XCTAssertEqual(editor.notesTextView.string, "**word**")
        XCTAssertEqual(editor.currentNotesText, "**word**")
    }

    func testClickingABoxInViewTicksItAndSaves() async {
        let (state, editor) = makeEditor(notes: "- [ ] Ship")
        editor.toggleChecklistItem(atBoxLocation: 2)
        XCTAssertEqual(editor.currentNotesText, "- [x] Ship")
        XCTAssertTrue(editor.notesTextView.string.hasPrefix("\u{2611}"))
        for _ in 0..<50 where state.tasks.first?.notes != "- [x] Ship" {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(state.tasks.first?.notes, "- [x] Ship")
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<100 where !done() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// The editor's own ticks are not another device's change.
    func testEditingTheNotesAfterTickingABoxIsNotAConflict() async {
        let (state, editor) = makeEditor(notes: "- [ ] Ship\n- [ ] Tell")
        editor.toggleChecklistItem(atBoxLocation: 2)
        await settle { state.tasks.first?.notes == "- [x] Ship\n- [ ] Tell" }
        editor.toggleChecklistItem(atBoxLocation: 13)
        await settle { state.tasks.first?.notes == "- [x] Ship\n- [x] Tell" }

        editor.setNotesMode(.edit, focus: false)
        editor.notesTextView.string = "- [x] Ship\n- [x] Tell\nDone today"
        editor.saveTask()
        await settle { state.tasks.first?.notes?.hasSuffix("Done today") == true }

        XCTAssertEqual(state.tasks.first?.notes, "- [x] Ship\n- [x] Tell\nDone today")
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    /// Notes changed on another device while the editor shows the old ones
    /// go through the queue, which asks, instead of being written over.
    func testTickingABoxInNotesChangedElsewhereAsksFirst() async {
        let (state, editor) = makeEditor(notes: "- [ ] Ship")
        state.tasks[0].notes = "- [ ] Ship\n- [ ] Added on the phone"
        editor.toggleChecklistItem(atBoxLocation: 2)
        // Waiting to be sent, or already waiting for an answer.
        await settle { state.pendingEditCount + state.pendingEditConflicts.count > 0 }

        XCTAssertEqual(state.pendingEditCount + state.pendingEditConflicts.count, 1)
    }

    /// A later change elsewhere is kept when Done saves something else.
    func testDoneAfterATickKeepsNotesChangedElsewhere() async {
        let (state, editor) = makeEditor(notes: "- [ ] Ship")
        editor.toggleChecklistItem(atBoxLocation: 2)
        await settle { state.tasks.first?.notes == "- [x] Ship" }
        try? await Task.sleep(nanoseconds: 50_000_000)
        state.tasks[0].notes = "Rewritten on the phone"

        editor.titleField.stringValue = "New title"
        editor.saveTask()
        await settle { state.tasks.first?.title == "New title" }

        XCTAssertEqual(state.tasks.first?.title, "New title")
        XCTAssertEqual(state.tasks.first?.notes, "Rewritten on the phone")
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testReturnAndShortcutsReachTheNotes() throws {
        let (_, editor) = makeEditor(notes: "- [x] one")
        let window = NSWindow(contentViewController: editor)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        editor.setNotesMode(.edit, focus: true)
        XCTAssertTrue(window.firstResponder === editor.notesTextView)
        editor.notesTextView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(editor.notesTextView.string, "- [x] one\n- [ ] ")

        let shortcuts: [(String, NSEvent.ModifierFlags, String)] = [
            ("b", [.command], "**word**"),
            ("i", [.command], "_word_"),
            ("k", [.command], "[word](https://)"),
            ("x", [.command, .shift], "~~word~~")
        ]
        for (key, modifiers, expected) in shortcuts {
            editor.notesTextView.string = "word"
            editor.notesTextView.setSelectedRange(NSRange(location: 0, length: 4))
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
            ))
            XCTAssertTrue(window.performKeyEquivalent(with: event), key)
            XCTAssertEqual(editor.notesTextView.string, expected)
        }
    }

    /// The View / Edit switch replaces the "Edit Task" title, stays put
    /// across modes, and keeps the editor at the popover's 320 pt.
    func testViewEditSwitchStaysInPlaceAndFitsThePopover() throws {
        let (_, editor) = makeEditor(notes: "**Bold**")
        let window = NSWindow(contentViewController: editor)
        window.setContentSize(NSSize(width: 320, height: 480))
        window.layoutIfNeeded()
        let control = try XCTUnwrap(editor.notesModeControl)
        XCTAssertEqual(editor.notesMode, .view)
        let viewFrame = control.convert(control.bounds, to: nil)

        editor.setNotesMode(.edit, focus: false)
        window.layoutIfNeeded()
        let editFrame = control.convert(control.bounds, to: nil)
        XCTAssertEqual(editFrame.minX, viewFrame.minX, accuracy: 0.5)
        XCTAssertEqual(window.contentLayoutRect.width, 320, accuracy: 0.5)
        if let back = editor.backButton {
            XCTAssertLessThanOrEqual(back.convert(back.bounds, to: nil).maxX, viewFrame.minX)
            XCTAssertEqual(back.title, "")
            XCTAssertEqual(back.toolTip, "Tasks", "the arrow names where it goes back to")
            XCTAssertEqual(back.accessibilityLabel(), "Back to Tasks")
        }
        XCTAssertEqual(editFrame.width, viewFrame.width, accuracy: 0.5)
        window.orderOut(nil)
    }

    func testRenderedLinksOpenAndAppLinksNeedAnApp() {
        let none = TaskAppLinkResolver { _ in nil }
        let slack = TaskAppLinkResolver { _ in "Slack" }
        let source = "[chat](slack://channel?id=1) [site](https://example.com)"
        let without = MarkdownNotesRenderer.render(source, font: .systemFont(ofSize: 13), color: .labelColor, appResolver: none)
        XCTAssertEqual(without.string, "chat site")
        XCTAssertNil(without.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertEqual(without.attribute(.link, at: 5, effectiveRange: nil) as? URL, URL(string: "https://example.com"))
        let with = MarkdownNotesRenderer.render(source, font: .systemFont(ofSize: 13), color: .labelColor, appResolver: slack)
        XCTAssertEqual(with.attribute(.link, at: 0, effectiveRange: nil) as? URL, URL(string: "slack://channel?id=1"))
    }

    func testViewModeGrowsTheNotesBoxToFitAndEditKeepsIt() {
        let (_, short) = makeEditor(notes: "One line")
        XCTAssertEqual(short.notesHeightConstraint?.constant, 62)

        let long = (1...6).map { "- [ ] Item \($0)" }.joined(separator: "\n")
        let (_, editor) = makeEditor(notes: "# Agenda\n" + long)
        let grown = editor.notesHeightConstraint?.constant ?? 0
        XCTAssertGreaterThan(grown, 62)
        XCTAssertLessThanOrEqual(grown, 200)

        editor.setNotesMode(.edit, focus: false)
        XCTAssertEqual(editor.notesHeightConstraint?.constant, grown)
    }

    func testAWideHeaderShowsEveryFormatButtonAndTrimsTheAaMenu() throws {
        let (_, editor) = makeEditor(notes: "x")
        editor.setNotesMode(.edit, focus: false)
        let buttons = try XCTUnwrap(editor.formatButtons)
        let visible = { buttons.arrangedSubviews.filter { !$0.isHidden }.compactMap { $0.accessibilityLabel() ?? ($0 as? NSButton)?.title } }

        editor.fitFormatButtons(toHeaderWidth: 320)
        XCTAssertFalse(editor.showsAllFormatButtons, "the 320 pt popover keeps the short set")
        XCTAssertEqual(visible().count, 4)

        editor.fitFormatButtons(toHeaderWidth: 600)
        XCTAssertTrue(editor.showsAllFormatButtons)
        XCTAssertEqual(visible().count, 8)
        XCTAssertEqual(editor.formatMenu().items.map(\.title), ["Numbered List", "Quote", "Strikethrough"])

        editor.fitFormatButtons(toHeaderWidth: 330)
        XCTAssertFalse(editor.showsAllFormatButtons)
        XCTAssertEqual(visible().count, 4)
        XCTAssertEqual(editor.formatMenu().items.count, 7)
    }

    func testAaMenuListsOnlyFormatsWithoutAButton() {
        let (_, editor) = makeEditor(notes: "x")
        XCTAssertEqual(
            editor.formatMenu().items.map(\.title),
            ["Heading", "Bullet List", "Numbered List", "Quote", "Link\u{2026}", "Code", "Strikethrough"]
        )
    }

    func testMarkdownSettingDefaultsOnAndPersists() {
        let suiteName = "dev.crazytan.TaskMenu.tests.markdownsetting.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(userDefaults: userDefaults)
        XCTAssertTrue(state.markdownNotesEnabled)
        state.markdownNotesEnabled = false
        XCTAssertFalse(AppState(userDefaults: userDefaults).markdownNotesEnabled)
    }
}
