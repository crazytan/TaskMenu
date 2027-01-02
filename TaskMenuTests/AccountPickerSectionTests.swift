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
        XCTAssertEqual(items.map(\.account?.id), ["a", "b"])
    }

    func testALongEmailIsShortenedInTheMiddle() {
        let email = "a.very.long.name.that.goes.on.and.on@a-long-department-name.example.com"
        var long = account("b")
        long.email = email
        let accounts = [account("a"), long]

        let header = TaskListPickerSection.sections(taskLists: [list("1", "a"), list("2", "b")], accounts: accounts)[1]
        let item = TaskListPickerSection.newListItems(accounts: accounts)[1]

        XCTAssertEqual(header.title, "a.very.long.n…me.example.com")
        XCTAssertEqual(header.title?.count, 28)
        XCTAssertEqual(header.account?.email, email)
        XCTAssertEqual(item.title, "New List in a.very.long.n…me.example.com…")
        XCTAssertEqual(item.account?.email, email)
        XCTAssertEqual(
            "Sign in again in Settings: \(email)".withEmailsShortened(to: 17),
            "Sign in again in Settings: a.very.l…mple.com"
        )
        XCTAssertEqual("A long message without an address".withEmailsShortened(to: 17), "A long message without an address")
    }

    func testTheNewListFieldNamesTheAccountOnlyWithSeveral() {
        let accounts = [account("a"), account("b")]

        XCTAssertEqual(TaskListPickerSection.newListPlaceholder(accountID: "b", accounts: accounts), "List in b@example.com")
        XCTAssertEqual(TaskListPickerSection.newListPlaceholder(accountID: nil, accounts: [account("a")]), "List name")
    }
}
