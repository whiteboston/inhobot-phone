import XCTest
@testable import InhoBotCore

/// Them to-do list.
final class TodosTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Chicago")!
        return c
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 22))! }

    func testReadsTheBoardsList() throws {
        let json = """
        {"todos": [{"id": "todo-0123456789ab", "title": "Finish the directory", "notes": "Clubs first.", "due": "2026-12-23", "suggested": "qa",
          "agent": "qa", "agent_name": "Tech", "status": "needs_owner", "line": "Which city?", "line_by": "Tech", "line_at": "2026-12-22T15:00:00Z",
          "sent_at": "", "done_at": "", "done_by": "", "created_at": "2026-12-22T14:00:00Z", "created_by": "Jamie", "updated_at": "2026-12-22T15:00:00Z",
          "log": [{"at": "2026-12-22T15:00:00Z", "by": "Tech", "text": "Which city?"}]},
          {"id": "todo-0123456789ac", "title": "Plan 2027", "notes": "", "due": "", "suggested": "", "agent": "", "agent_name": "", "status": "someday",
          "line": "", "line_by": "", "line_at": "", "done_at": "", "done_by": "", "log": []}],
         "done": []}
        """
        let list = try JSONDecoder().decode(BoardTodos.self, from: Data(json.utf8))
        XCTAssertEqual(list.needsHer.map(\.agentName), ["Tech"])
        XCTAssertEqual(list.toDo.map(\.title), ["Plan 2027"])       // a status this app doesn't know still shows
        XCTAssertNotNil(list.todos[0].lineDate)
        XCTAssertEqual(list.caption(now: now, calendar: calendar), "1 needs you · Finish the directory: due tomorrow")
        XCTAssertEqual(BoardTodos().caption(now: now, calendar: calendar), "Nothing on the list")
    }

    func testRunItOnClaudeOrCodex() throws {
        let json = #"{"todos": [{"id": "todo-0123456789ad", "title": "Build it", "notes": "", "due": "", "suggested": "qa", "runs_on": "codex", "agent": "", "agent_name": "", "status": "open", "line": "", "line_by": "", "line_at": "", "done_at": "", "done_by": "", "log": []}], "done": []}"#
        let todo = try XCTUnwrap(JSONDecoder().decode(BoardTodos.self, from: Data(json.utf8)).todos.first)
        XCTAssertEqual(todo.runner, .codex)
        XCTAssertTrue(todo.message(note: "", runner: .codex).contains("Run it on Codex."))
        XCTAssertFalse(todo.message(note: "").contains("Run it on"))
        XCTAssertNil(BoardTodo(id: "a", title: "b", runsOn: "").runner)
    }

    func testTalkCarriesHerWordsToMain() {
        let text = TodoTalk.message("  Finish the directory and give it to Codex.\n")
        XCTAssertTrue(text.hasPrefix(TodoTalk.opening))
        XCTAssertTrue(text.contains("\n\nFinish the directory and give it to Codex.\n\n"))
        XCTAssertTrue(text.contains("or to run it on Claude or Codex, hand it over now"))
    }

    func testDatesInEverydayWords() throws {
        func due(_ text: String) throws -> TodoDue { try XCTUnwrap(TodoDue(text, now: now, calendar: calendar)) }
        XCTAssertEqual(try due("2026-12-22").label, "Due today")
        XCTAssertEqual(try due("2026-12-23").label, "Due tomorrow")
        XCTAssertEqual(try due("2027-01-15").label, "Due Fri, Jan 15")
        XCTAssertFalse(try due("2027-01-15").isSoon)
        XCTAssertEqual(try due("2026-12-20").label, "Late, was due Sun, Dec 20")
        XCTAssertTrue(try due("2026-12-20").isLate)
        XCTAssertNil(TodoDue("", now: now, calendar: calendar))
        XCTAssertEqual(TodoDue.string(now, calendar: calendar), "2026-12-22")
    }

    func testTheMessageCarriesTheTodoHerNoteAndNoApproval() {
        let todo = BoardTodo(id: "todo-0123456789ab", title: "Finish the directory", notes: "Clubs first.", due: "2027-01-15")
        let text = todo.message(note: "  Start with Austin. ")
        XCTAssertTrue(text.hasPrefix("To-do from my list (todo-0123456789ab): “Finish the directory”\n\nClubs first.\n\nDue 2027-01-15.\n\nMy note: Start with Austin.\n\n"))
        XCTAssertTrue(text.contains("todo_update"))
        XCTAssertTrue(text.contains("not an OK to send, publish, merge or pay"))
        XCTAssertFalse(BoardTodo(id: "todo-0123456789ab", title: "Plan").message(note: " ").contains("My note"))
    }
}
