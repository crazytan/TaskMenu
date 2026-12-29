import XCTest
@testable import TaskMenu

final class AccountPickerSectionTests: XCTestCase {
    private func list(_ id: String, _ accountID: String?) -> TaskList {
        TaskList(id: id, title: id, selfLink: nil, updated: nil, accountID: accountID)
    }

    private func account(_ id: String, needsSignIn: Bool = false) -> SignedInAccount {
        SignedInAccount(id: id, email: "\(id)@example.com", isDefault: id == "a", needsSignIn: needsSignIn)
    }

    func testOneAccountHasNoHeaders() {
        let sections = TaskListPickerSection.sections(taskLists: [list("1", "a"), list("2", "a")], accounts: [account("a")])

        XCTAssertEqual(sections.count, 1)
        XCTAssertNil(sections.first?.title)
        XCTAssertEqual(TaskListPickerSection.newListItems(accounts: [account("a")]).map(\.title), ["New List…"])
    }

    func testSeveralAccountsHaveOneHeaderEach() {
        let sections = TaskListPickerSection.sections(
            taskLists: [list("1", "a"), list("2", "a"), list("3", "b")],
            accounts: [account("a"), account("b")]
        )

        XCTAssertEqual(sections.map(\.title), ["a@example.com", "b@example.com"])
        XCTAssertEqual(sections.flatMap(\.rows).map(\.header), ["a@example.com", nil, "b@example.com"])
    }

    func testNewListIsOfferedForEachAccountThatWorks() {
        let items = TaskListPickerSection.newListItems(
            accounts: [account("a"), account("b"), account("c", needsSignIn: true)]
        )

        XCTAssertEqual(items.map(\.title), ["New List in a@example.com…", "New List in b@example.com…"])
        XCTAssertEqual(items.map(\.accountID), ["a", "b"])
    }
}
