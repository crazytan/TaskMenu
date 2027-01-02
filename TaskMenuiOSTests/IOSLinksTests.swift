import SwiftUI
import XCTest
@testable import TaskMenu

/// Addresses in titles and plain notes that a tap opens.
@MainActor
final class IOSLinksTests: XCTestCase {
    func testAddressesInATitleBecomeLinksAndTheTextStays() throws {
        let title = "🎉 Read https://example.com/a and README.md, ask sam@example.com or slack://open"
        let text = TaskLinks.linked(title)
        XCTAssertEqual(String(text.characters), title)
        let links = text.runs.compactMap { run in run.link.map { (String(text[run.range].characters), $0.absoluteString) } }
        XCTAssertEqual(links.map(\.0), ["https://example.com/a", "sam@example.com"])
        XCTAssertEqual(links.map(\.1), ["https://example.com/a", "mailto:sam@example.com"])
    }

    func testTheOpenTaskListsEachAddressOnce() {
        let addresses = TaskLinks.addresses(in: "www.example.com, www.example.com and sam@example.com")
        XCTAssertEqual(addresses.map(\.text), ["www.example.com", "sam@example.com"])
        // For "www." iOS adds http or https, depending on its version.
        XCTAssertEqual(
            addresses.map { $0.url.scheme?.replacingOccurrences(of: "https", with: "http") },
            ["http", "mailto"]
        )
        XCTAssertTrue(TaskLinks.addresses(in: "Update README.md").isEmpty)
    }

    // MARK: - Plain notes

    private func shown(_ notes: String, formatsMarkdown: Bool = false) -> (NotesTextView, UIWindow) {
        let view = NotesTextView()
        view.formatsMarkdown = formatsMarkdown
        view.show(notes)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(view)
        view.frame = CGRect(x: 0, y: 100, width: 320, height: 200)
        window.makeKeyAndVisible()
        view.layoutIfNeeded()
        return (view, window)
    }

    /// The middle of `word` in the view.
    private func point(of word: String, in view: UITextView) throws -> CGPoint {
        let range = (view.text as NSString).range(of: word)
        let start = try XCTUnwrap(view.position(from: view.beginningOfDocument, offset: range.location))
        let end = try XCTUnwrap(view.position(from: start, offset: range.length))
        let rect = view.firstRect(for: try XCTUnwrap(view.textRange(from: start, to: end)))
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func underlined(_ word: String, in view: UITextView) -> Bool {
        let location = (view.text as NSString).range(of: word).location
        return view.textStorage.attribute(.underlineStyle, at: location, effectiveRange: nil) != nil
    }

    func testAnAddressInPlainNotesOpensUntilTypingStarts() throws {
        let (view, window) = shown("Ask first\nsam@example.com today")
        defer { window.isHidden = true }
        let address = try point(of: "sam@example.com", in: view)
        XCTAssertEqual(view.link(at: address)?.absoluteString, "mailto:sam@example.com")
        XCTAssertNil(view.link(at: try point(of: "Ask", in: view)))
        XCTAssertNil(view.link(at: try point(of: "today", in: view)))
        XCTAssertTrue(underlined("sam", in: view))

        XCTAssertTrue(view.becomeFirstResponder())
        XCTAssertNil(view.link(at: address), "a tap places the cursor")
        XCTAssertFalse(underlined("sam", in: view))
        view.insertText("!")
        XCTAssertTrue(view.text.contains("sam@example.com"))

        view.resignFirstResponder()
        XCTAssertNotNil(view.link(at: address))
        XCTAssertTrue(underlined("sam", in: view))
    }

    func testMarkdownNotesAreEditedAsTyped() throws {
        let (view, window) = shown("sam@example.com", formatsMarkdown: true)
        defer { window.isHidden = true }
        XCTAssertNil(view.link(at: try point(of: "sam@example.com", in: view)))
        XCTAssertFalse(underlined("sam", in: view))
        view.formatsMarkdown = false
        XCTAssertTrue(underlined("sam", in: view))
    }
}
