import AppKit
import XCTest
@testable import TaskMenu

/// The editor's title wraps instead of scrolling sideways (#33): one line for
/// a short title, growing a line at a time up to a cap (three lines in the
/// popover), and staying one paragraph as in Google Tasks.
@MainActor
final class TaskTitleFieldTests: XCTestCase {
    private let longTitle = String(repeating: "Call the insurance company about the windshield claim ", count: 6)
    private let twoLineTitle = "Call the insurance company about the windshield claim and the rental"

    private func makeField(_ text: String, width: CGFloat = 296, maximumLines: Int = 3) -> TaskTitleField {
        let field = TaskTitleField()
        field.font = .systemFont(ofSize: 13, weight: .medium)
        field.bezelStyle = .roundedBezel
        field.maximumLines = maximumLines
        field.stringValue = text
        field.frame = NSRect(x: 0, y: 0, width: width, height: 22)
        return field
    }

    private func height(_ field: TaskTitleField) -> CGFloat {
        field.intrinsicContentSize.height
    }

    func testAShortTitleIsOneLineHigh() {
        let short = makeField("Walk")
        let plain = NSTextField()
        plain.font = short.font
        plain.bezelStyle = .roundedBezel
        plain.stringValue = "Walk"
        XCTAssertEqual(height(short), plain.intrinsicContentSize.height, accuracy: 1)
    }

    func testAnEmptyTitleIsOneLineHigh() {
        XCTAssertEqual(height(makeField("")), height(makeField("Walk")), accuracy: 0.5)
    }

    func testALongerTitleWrapsOntoMoreLines() {
        let one = height(makeField("Walk"))
        let two = height(makeField(twoLineTitle))
        XCTAssertGreaterThan(two, one + 8, "wraps onto a second line")
        XCTAssertLessThan(two, one * 2.5, "no taller than two lines")
    }

    func testAVeryLongTitleStopsAtThreeLines() {
        let one = height(makeField("Walk"))
        let capped = height(makeField(longTitle))
        let line = height(makeField(twoLineTitle)) - one
        XCTAssertEqual(capped, one + 2 * line, accuracy: 1, "three lines, then it scrolls")
    }

    func testTheCapCanBeRaised() {
        let three = height(makeField(longTitle, maximumLines: 3))
        let five = height(makeField(longTitle, maximumLines: 5))
        XCTAssertGreaterThan(five, three + 16)
    }

    func testANarrowerFieldWrapsSooner() {
        XCTAssertGreaterThan(height(makeField(twoLineTitle, width: 200)), height(makeField(twoLineTitle, width: 296)))
    }

    func testLineBreaksBecomeSpaces() {
        XCTAssertEqual(TaskTitleField.singleParagraph("Buy\nmilk\r\nand\rbread"), "Buy milk  and bread")
        XCTAssertEqual(TaskTitleField.singleParagraph("Buy milk"), "Buy milk")
    }

    func testTheFieldWraps() {
        let field = makeField("Walk")
        XCTAssertEqual(field.cell?.wraps, true)
        XCTAssertEqual(field.cell?.isScrollable, false)
        XCTAssertFalse(field.usesSingleLineMode)
    }

    // MARK: - In the editor

    private func makeEditor(title: String, onDismiss: @escaping () -> Void = {}) -> (AppState, TaskDetailAppKitViewController) {
        let state = AppState()
        let task = TaskItem(id: "t1", title: title, notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil)
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: onDismiss)
        _ = controller.view
        return (state, controller)
    }

    func testTheEditorsTitleIsAWrappingFieldCappedAtThreeLines() {
        let (_, controller) = makeEditor(title: longTitle)
        let field = controller.titleField as NSTextField
        XCTAssertTrue(field is TaskTitleField)
        XCTAssertEqual((field as? TaskTitleField)?.maximumLines, 3)
        XCTAssertEqual(field.cell?.wraps, true)
    }

    func testReturnInTheTitleSavesAndCloses() async throws {
        let suiteName = "dev.crazytan.TaskMenu.tests.titlefield.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(api: DemoTasksAPI(), userDefaults: userDefaults)
        state.isSignedIn = true
        state.taskLists = (try? await DemoTasksAPI().listTaskLists()) ?? []
        state.selectedListId = "demo-today"
        await state.refreshTasks()
        let walk = try XCTUnwrap(state.tasks.first { $0.id == "today-walk" })
        var dismissCount = 0
        let controller = TaskDetailAppKitViewController(appState: state, task: walk, onDismiss: { dismissCount += 1 })
        _ = controller.view
        controller.titleField.stringValue = "Evening walk"

        let handled = controller.control(
            controller.titleField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewline(_:))
        )

        XCTAssertTrue(handled)
        for _ in 0..<50 where dismissCount == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(dismissCount, 1)
        XCTAssertEqual(state.tasks.first { $0.id == "today-walk" }?.title, "Evening walk")
    }

    func testOptionReturnNeverInsertsALineBreak() {
        let (_, controller) = makeEditor(title: "Walk")
        XCTAssertTrue(controller.control(
            controller.titleField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertLineBreak(_:))
        ))
        XCTAssertTrue(controller.control(
            controller.titleField,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))
        ))
    }
}
