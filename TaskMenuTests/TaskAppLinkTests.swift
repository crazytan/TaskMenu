import AppKit
import XCTest
@testable import TaskMenu

/// App links (`claude://`, `slack://`, …) in task titles and notes (#35):
/// a short list of schemes, each linked only when an app on this Mac opens
/// it. The resolver is faked so the tests don't depend on installed apps.
final class TaskAppLinkTests: XCTestCase {
    /// Claims an app for `claude` and `slack` only.
    private let resolver = TaskAppLinkResolver { url in
        ["claude": "Claude", "slack": "Slack"][url.scheme?.lowercased() ?? ""]
    }

    /// Claims an app for every scheme, so only the allow-list decides.
    private let everything = TaskAppLinkResolver { _ in "Some App" }

    private func links(_ text: String, _ resolver: TaskAppLinkResolver? = nil) -> [TaskTextLink] {
        taskTextLinks(in: text, appResolver: resolver ?? self.resolver)
    }

    func testAnAppLinkIsDetectedWithItsRangeURLAndApp() throws {
        let text = "Resume claude://claude.ai/code/session_01AbC now"
        let link = try XCTUnwrap(links(text).first)

        XCTAssertEqual((text as NSString).substring(with: link.range), "claude://claude.ai/code/session_01AbC")
        XCTAssertEqual(link.url, URL(string: "claude://claude.ai/code/session_01AbC"))
        XCTAssertEqual(link.appName, "Claude")
    }

    func testTrailingPunctuationStaysOutOfAnAppLink() {
        let text = "Thread (slack://channel?id=C1)."
        XCTAssertEqual(links(text).map { (text as NSString).substring(with: $0.range) }, ["slack://channel?id=C1"])
    }

    func testAnAllowedLinkWithNoAppOnThisMacStaysPlain() {
        XCTAssertTrue(links("Standup zoommtg://zoom.us/join?confno=1").isEmpty)
    }

    func testUnlistedAndUnsafeSchemesStayPlainEvenWithAnApp() {
        for text in [
            "Old foo-app://open/42",
            "Open file:///Users/someone/notes.txt",
            "Run javascript:alert(1)",
            "Connect ssh://host.example.com",
            "Upload to ftp://files.example.com"
        ] {
            XCTAssertTrue(links(text, everything).isEmpty, text)
        }
    }

    func testEveryAllowedSchemeLinks() {
        for scheme in TaskAppLinkResolver.allowedSchemes {
            let text = "Open \(scheme)://open/item42 today"
            let found = links(text, everything)
            XCTAssertEqual(found.count, 1, scheme)
            XCTAssertEqual(found.first?.url.scheme, scheme)
        }
    }

    func testTheListIsShortAndStartsWithClaude() {
        XCTAssertEqual(
            TaskAppLinkResolver.allowedSchemes,
            ["claude", "slack", "zoommtg", "msteams", "notion", "obsidian", "things", "linear", "figma", "vscode", "message"]
        )
    }

    func testWebAndMailLinksAreUnchangedAndNameNoApp() {
        let text = "Read https://example.com or mail a@example.com"
        let found = links(text, TaskAppLinkResolver { _ in nil })
        XCTAssertEqual(found.map(\.url.absoluteString), ["https://example.com", "mailto:a@example.com"])
        XCTAssertEqual(found.map(\.appName), [nil, nil])
    }

    func testAppLinksAndWebLinksTogether() {
        let text = "Plan https://example.com/p then claude://resume/1"
        XCTAssertEqual(links(text).map(\.url.absoluteString), ["https://example.com/p", "claude://resume/1"])
    }

    // MARK: - Where they show

    @MainActor
    func testTitleMarksTheAppLinkAndNamesTheApp() throws {
        let title = "Review claude://resume/1"
        let attributed = TaskLinkText.attributedTitle(
            title,
            font: .systemFont(ofSize: 13),
            color: .labelColor,
            isCompleted: false,
            appResolver: resolver
        )
        let start = (title as NSString).range(of: "claude://").location
        XCTAssertEqual(attributed.attribute(.taskLinkURL, at: start, effectiveRange: nil) as? URL, URL(string: "claude://resume/1"))
        XCTAssertEqual(attributed.attribute(.taskLinkToolTip, at: start, effectiveRange: nil) as? String, "Open in Claude")
        XCTAssertNil(attributed.attribute(.taskLinkToolTip, at: 0, effectiveRange: nil))
    }

    @MainActor
    func testTheRowLabelShowsWhichAppOpensTheLink() throws {
        let label = TaskTitleLinkLabel(labelWithString: "")
        label.attributedStringValue = TaskLinkText.attributedTitle(
            "Docs claude://resume/1",
            font: .systemFont(ofSize: 13),
            color: .labelColor,
            isCompleted: false,
            appResolver: resolver
        )
        label.frame = NSRect(x: 0, y: 0, width: 300, height: 20)

        let region = try XCTUnwrap(label.linkRegions().first)
        XCTAssertEqual(label.linkToolTip(at: NSPoint(x: region.rect.midX, y: region.rect.midY)), "Open in Claude")
        XCTAssertNil(label.linkToolTip(at: NSPoint(x: 2, y: 10)), "\"Docs\" keeps the row's own tooltip")
    }

    @MainActor
    func testNotesLinkTheAppLinkWithATooltip() throws {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        textView.string = "Resume: claude://resume/1\nOld: foo-app://open/42"
        TaskLinkText.applyLinks(to: textView, appResolver: resolver)

        let storage = try XCTUnwrap(textView.textStorage)
        let start = (storage.string as NSString).range(of: "claude://").location
        XCTAssertEqual(storage.attribute(.link, at: start, effectiveRange: nil) as? URL, URL(string: "claude://resume/1"))
        XCTAssertEqual(storage.attribute(.toolTip, at: start, effectiveRange: nil) as? String, "Open in Claude")
        let other = (storage.string as NSString).range(of: "foo-app://").location
        XCTAssertNil(storage.attribute(.link, at: other, effectiveRange: nil))
        XCTAssertEqual(textView.string, "Resume: claude://resume/1\nOld: foo-app://open/42")
    }
}
