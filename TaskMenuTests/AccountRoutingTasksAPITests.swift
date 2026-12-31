import XCTest
@testable import TaskMenu

@MainActor
final class AccountRoutingTasksAPITests: XCTestCase {
    private var first: ServerTasksAPI!
    private var second: ServerTasksAPI!
    private var router: AccountRoutingTasksAPI!

    override func setUp() async throws {
        first = ServerTasksAPI(
            taskLists: [TaskList(id: "a", title: "A", selfLink: nil, updated: nil)],
            tasksByListID: [:]
        )
        second = ServerTasksAPI(
            taskLists: [TaskList(id: "b", title: "B", selfLink: nil, updated: nil)],
            tasksByListID: [:]
        )
        router = AccountRoutingTasksAPI(mainAPI: first)
        router.sessions = [
            GoogleAccountSession(account: GoogleAccount(id: "111", email: nil), auth: nil, api: first),
            GoogleAccountSession(account: GoogleAccount(id: "222", email: nil), auth: nil, api: second),
        ]
        router.accountIDOfList = { ["a": "111", "b": "222"][$0] }
    }

    func testEachRequestReachesItsListsAccount() async throws {
        _ = try await router.createTask(listId: "b", title: "x", notes: nil, due: nil, parentId: nil)
        _ = try await router.createTaskList(title: "y", accountID: "111")

        let toFirst = await first.writes
        let toSecond = await second.writes
        XCTAssertEqual(toFirst, ["createList y"])
        XCTAssertEqual(toSecond, ["create b x"])
    }

    func testARefusedSignInNamesItsAccount() async throws {
        await second.setRefusesSignIn(true)
        do {
            _ = try await router.listTasks(listId: "b", showCompleted: true, showHidden: true)
            XCTFail("Expected AccountSignInError")
        } catch let error as AccountSignInError {
            XCTAssertEqual(error.accountID, "222")
        }
    }

    func testOtherErrorsPassThrough() async throws {
        await second.setOffline(true)
        do {
            _ = try await router.listTasks(listId: "b", showCompleted: true, showHidden: true)
            XCTFail("Expected a network error")
        } catch APIError.networkError {
            // expected
        }
    }

    func testAListOfAnAccountThatLeftIsNotFound() async throws {
        do {
            _ = try await router.listTasks(listId: "gone", showCompleted: true, showHidden: true)
            XCTFail("Expected a 404")
        } catch APIError.serverError(404, _) {
            // expected
        }
    }

    /// A single account behaves as without the router.
    func testWithOneAccountErrorsAreNotWrapped() async throws {
        router.sessions = [router.sessions[0]]
        await first.setRefusesSignIn(true)
        do {
            _ = try await router.listTaskLists()
            XCTFail("Expected APIError.unauthorized")
        } catch APIError.unauthorized {
            // expected
        }
    }

    func testWithOneAccountLeftAnotherAccountsRequestIsNotSent() async throws {
        router.sessions = [router.sessions[0]]
        do {
            _ = try await router.createTaskList(title: "x", accountID: "222")
            XCTFail("Expected a 404")
        } catch APIError.serverError(404, _) {
            // expected
        }
        do {
            _ = try await router.createTask(listId: "b", title: "x", notes: nil, due: nil, parentId: nil)
            XCTFail("Expected a 404")
        } catch APIError.serverError(404, _) {
            // expected
        }

        let writes = await first.writes
        XCTAssertEqual(writes, [])
    }

    func testWithOneAccountARequestThatNamesNoOtherIsSent() async throws {
        router.sessions = [router.sessions[0]]
        _ = try await router.createTaskList(title: "x", accountID: nil)
        _ = try await router.createTaskList(title: "y", accountID: "111")
        // Not identified yet: it may be the one asked for.
        router.sessions = [GoogleAccountSession(account: nil, auth: nil, api: first)]
        _ = try await router.createTaskList(title: "z", accountID: "111")

        let writes = await first.writes
        XCTAssertEqual(writes, ["createList x", "createList y", "createList z"])
    }
}
