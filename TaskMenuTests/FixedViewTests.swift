import XCTest
@testable import TaskMenu

/// Today, Scheduled, All and Completed: which tasks they show, in which
/// order and under which headings.
final class FixedViewTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .gmt
        return calendar
    }()

    private func day(_ day: Int, month: Int = 12, year: Int = 2026, hour: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
    }

    private func task(
        _ id: String, due: String? = nil, isCompleted: Bool = false, parent: String? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: id, notes: nil, status: isCompleted ? .completed : .needsAction,
            due: due.map { $0 + "T00:00:00.000Z" }, selfLink: nil, parent: parent, position: nil, updated: nil
        )
    }

    private func shown(_ view: FixedView, _ tasks: [TaskItem], now: Date) -> [String] {
        tasks.filter { view.view.show.includes($0, now: now, calendar: calendar) }.map(\.id)
    }

    func testWhatEachViewShows() throws {
        let tasks = [
            task("late", due: "2026-12-20"), task("today", due: "2026-12-30"), task("tomorrow", due: "2026-12-31"),
            task("undated"), task("done", due: "2026-12-30", isCompleted: true),
        ]
        // Late in the evening: the day counts, not the hour.
        let now = try day(30, hour: 23)
        XCTAssertEqual(shown(.today, tasks, now: now), ["late", "today"])
        XCTAssertEqual(shown(.scheduled, tasks, now: now), ["late", "today", "tomorrow"])
        XCTAssertEqual(shown(.all, tasks, now: now), ["late", "today", "tomorrow", "undated"])
        XCTAssertEqual(shown(.completed, tasks, now: now), ["done"])
    }

    /// `Resources/DefaultViews.txt` is in the app, and all of it can be read.
    func testTheFileOfDefaultViews() {
        XCTAssertEqual(SettingsDefaults.views.map(\.id), FixedView.allCases.map(\.id))
        XCTAssertEqual(SettingsDefaults.views.map(\.name), ["Today", "Scheduled", "All", "Completed"])
        XCTAssertEqual(SettingsDefaults.views.map(\.show), [.dueToday, .scheduled, .open, .completed])
        XCTAssertEqual(SettingsDefaults.views.map(\.sort), [.dueDate, .dueDate, .byList, .lastModified])
        XCTAssertEqual(SettingsDefaults.views.map(\.showsCompleted), [false, false, false, true])
        XCTAssertTrue(SettingsDefaults.views.allSatisfy { $0.includesEveryAccount && $0.members.isEmpty })
        let read = SettingsText.parsePage(
            SettingsDefaults.viewsText, keys: [], current: AppSettings(), names: SettingsNames(), viewID: nil
        )
        XCTAssertEqual(read.skipped, [])
    }

    /// The widget has its own copy of them.
    func testTheWidgetsViewsAreTheAppsViews() throws {
        for view in TaskWidgetSource.views {
            let own = try XCTUnwrap(SettingsDefaults.view(withID: view.id))
            XCTAssertEqual(TaskWidgetBuiltInViews.view(withID: view.id), own)
        }
    }

    func testTodayCountsLikeTheMenuBar() throws {
        let now = try day(30, hour: 12)
        for task in [
            task("late", due: "2026-12-20"), task("today", due: "2026-12-30"), task("tomorrow", due: "2026-12-31"),
            task("undated"), task("done", due: "2026-12-30", isCompleted: true),
        ] {
            XCTAssertEqual(
                FixedView.today.view.show.includes(task, now: now, calendar: calendar),
                MenuBarCounterMode.dueToday.counts(task, now: now, calendar: calendar), task.id
            )
        }
    }

    func testADeadlineAloneIsNotADate() throws {
        var item = task("deadline")
        item.deadline = TaskDeadline(year: 2026, month: 12, day: 30)
        XCTAssertEqual(shown(.today, [item], now: try day(30)), [])
        XCTAssertEqual(shown(.scheduled, [item], now: try day(30)), [])
    }

    func testSubtasksAreRowsOfTheirOwnWhereDatesDecide() {
        let tasks = [task("parent", due: "2026-12-30"), task("child", due: "2026-12-30", parent: "parent")]
        XCTAssertEqual(FixedView.today.view.show.roots(of: tasks).map(\.id), ["parent", "child"])
        XCTAssertEqual(FixedView.scheduled.view.show.roots(of: tasks).map(\.id), ["parent", "child"])
        XCTAssertEqual(FixedView.all.view.show.roots(of: tasks).map(\.id), ["parent"])
    }

    /// Its count would be one more than its rows otherwise.
    func testAllShowsAnOpenSubtaskOfADoneTask() {
        XCTAssertEqual(FixedView.all.view.show.roots(of: [task("child", parent: "done")]).map(\.id), ["child"])
    }

    func testIDsAreFixedAndDistinct() {
        XCTAssertEqual(FixedView.today.id.uuidString, "F18ED000-0000-4000-8000-000000000001")
        XCTAssertEqual(Set(FixedView.allCases.map(\.id)).count, 4)
        for view in FixedView.allCases { XCTAssertEqual(FixedView(id: view.id), view) }
        XCTAssertNil(FixedView(id: UUID()))
    }

    func testEveryAccountsListsAreIn() {
        var home = TaskList(id: "a", title: "My Tasks", selfLink: nil, updated: nil)
        home.accountID = "one"
        var work = TaskList(id: "b", title: "My Tasks", selfLink: nil, updated: nil)
        work.accountID = "two"
        var projects = TaskList(id: "c", title: "Projects", selfLink: nil, updated: nil)
        projects.accountID = "two"
        let lists = [home, work, projects]
        XCTAssertEqual(FixedView.today.view.lists(in: lists).map(\.id), ["a", "b", "c"])
        // Only a title that two accounts share needs the account.
        XCTAssertEqual(SavedViewPresentation.rowTag(for: work, among: lists, accountName: "Work"), "My Tasks · Work")
        XCTAssertEqual(SavedViewPresentation.rowTag(for: projects, among: lists, accountName: "Work"), "Projects")
    }

    func testHeadings() throws {
        let now = try day(30, hour: 9)
        func heading(_ due: String, in view: FixedView = .scheduled) -> FixedViewHeading? {
            .of(task("t", due: due), listID: "l", in: view, now: now, calendar: calendar)
        }
        XCTAssertEqual(heading("2026-12-29"), .overdue)
        XCTAssertEqual(heading("2026-12-30"), .today)
        XCTAssertEqual(heading("2026-12-31"), .tomorrow)
        XCTAssertEqual(heading("2027-01-01"), .day(try day(1, month: 1, year: 2027)))
        XCTAssertEqual(heading("2026-12-30", in: .all), .list("l"))
        XCTAssertNil(heading("2026-12-30", in: .completed))
    }

    func testDayTitles() throws {
        let locale = Locale(identifier: "en_US")
        let title = { (date: Date, now: Date) in
            FixedViewHeading.day(date).title(now: now, calendar: self.calendar, locale: locale)
        }
        XCTAssertEqual(title(try day(24), try day(20)), "Thursday, Dec 24")
        // The year only where it is another one.
        XCTAssertEqual(title(try day(4, month: 1, year: 2027), try day(20))?.contains("2027"), true)
    }

    func testSectionsKeepTheOrder() {
        let sections = FixedViewHeading.sections([1, 2, 11, 12, 3]) { $0 > 10 ? .today : .overdue }
        XCTAssertEqual(sections.map(\.items), [[1, 2], [11, 12], [3]])
    }

    func testANewTaskShowsUpWhereItIsAdded() throws {
        let now = try day(30, hour: 15)
        XCTAssertEqual(FixedView.today.newTaskDueDate(now: now, calendar: calendar), try day(30))
        XCTAssertEqual(FixedView.scheduled.newTaskDueDate(now: now, calendar: calendar), try day(30))
        XCTAssertNil(FixedView.all.newTaskDueDate(now: now, calendar: calendar))
    }

    /// What is stored and synced for the views people already have must not
    /// change, or every device would see an edit.
    func testAViewWithoutTheNewFieldsIsStoredAsBefore() throws {
        let view = SavedView(
            id: UUID(), name: "Mine", members: [], searchText: "", showsCompleted: true, sort: .byList, defaultListID: nil
        )
        let keys = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(view)) as? [String: Any]
        ).keys
        XCTAssertEqual(
            Set(keys), ["id", "name", "members", "searchText", "showsCompleted", "sort", "isSortReversed"]
        )
        let today = FixedView.today.view
        XCTAssertEqual(try JSONDecoder().decode(SavedView.self, from: JSONEncoder().encode(today)), today)
    }

    func testAViewCanNameItsLists() {
        var chosen = TaskList(id: "a", title: "A", selfLink: nil, updated: nil)
        chosen.accountID = "one"
        var other = TaskList(id: "b", title: "B", selfLink: nil, updated: nil)
        other.accountID = "one"
        var whole = TaskList(id: "c", title: "C", selfLink: nil, updated: nil)
        whole.accountID = "two"
        let view = SavedView(
            id: UUID(), name: "Mine",
            members: [
                SavedViewAccountMember(accountID: "one", includesAllLists: false, listIDs: ["a", "gone"]),
                SavedViewAccountMember(accountID: "two", includesAllLists: true, listIDs: [])
            ],
            searchText: "", showsCompleted: true, sort: .byList, defaultListID: nil
        )
        XCTAssertEqual(view.lists(in: [chosen, other, whole]).map(\.id), ["a", "c"])
    }
}
