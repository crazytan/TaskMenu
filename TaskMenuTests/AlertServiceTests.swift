import XCTest
@testable import TaskMenu

/// `AlertService` on its own: one question at a time, each answered once.
@MainActor
final class AlertServiceTests: XCTestCase {
    private let alerts = AlertService()
    private var answers: [String] = []
    private let delete = InAppAlert.Button(title: "Delete", role: .destructive)

    private func alert(_ title: String = "Delete “Groceries”?") -> InAppAlert {
        InAppAlert(icon: .warning, title: title, message: "This can't be undone.", buttons: [.cancel, delete])
    }

    @discardableResult
    private func present(_ alert: InAppAlert) -> AlertService.ID? {
        alerts.present(alert) { self.answers.append("\(alert.title) \($0.title)") }
    }

    func testPresentShowsTheAlertUntilItIsAnswered() {
        XCTAssertNil(alerts.current)
        XCTAssertNotNil(present(alert("A")))
        XCTAssertEqual(alerts.current, alert("A"))
        XCTAssertTrue(answers.isEmpty)

        alerts.answer(delete)
        XCTAssertNil(alerts.current)
        XCTAssertEqual(answers, ["A Delete"])
    }

    func testCancelAnswersWithTheCancelButton() {
        present(alert("A"))
        alerts.cancel()
        XCTAssertNil(alerts.current)
        XCTAssertEqual(answers, ["A Cancel"])
    }

    /// A double click, or Return right after a click, answers only once.
    func testAnAlertIsAnsweredOnce() {
        present(alert("A"))
        alerts.answer(delete)
        alerts.answer(delete)
        alerts.cancel()
        XCTAssertEqual(answers, ["A Delete"])
    }

    /// A second question never replaces the one being read.
    func testASecondAlertIsRefusedWhileOneShows() {
        present(alert("A"))
        XCTAssertNil(present(alert("B")))
        XCTAssertEqual(alerts.current, alert("A"))
        alerts.answer(delete)
        XCTAssertNil(alerts.current)
        XCTAssertEqual(answers, ["A Delete"])
        XCTAssertNotNil(present(alert("B")), "free again once answered")
    }

    func testDismissTakesDownOnlyItsOwnAlertAndAnswersNothing() throws {
        let first = try XCTUnwrap(present(alert("A")))
        alerts.cancel()
        answers = []
        let second = try XCTUnwrap(present(alert("B")))
        XCTAssertNotEqual(first, second)

        alerts.dismiss(first)
        XCTAssertEqual(alerts.current, alert("B"), "a stale ID leaves the newer alert alone")
        alerts.dismiss(second)
        XCTAssertNil(alerts.current)

        present(alert("C"))
        alerts.dismissCurrent()
        XCTAssertNil(alerts.current)
        XCTAssertTrue(answers.isEmpty)
    }

    func testChangesAreReportedAndTheAlertIsGoneBeforeItsAnswerRuns() {
        var log: [String] = []
        alerts.onChange = { [alerts] in log.append(alerts.current?.title ?? "none") }
        alerts.present(alert("A")) { [alerts] button in
            log.append(button.title)
            // An answer may lead to the next question.
            alerts.present(self.alert("B")) { _ in }
        }
        alerts.answer(delete)
        XCTAssertEqual(log, ["A", "none", "Delete", "B"])
    }
}
