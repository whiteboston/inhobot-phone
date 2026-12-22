import Foundation

/// One line of a to-do's history, newest first.
public struct TodoLogLine: Codable, Sendable, Hashable {
    public let at: String
    public let by: String
    public let text: String

    public init(at: String, by: String, text: String) { self.at = at; self.by = by; self.text = text }

    public var date: Date? { BoardFeedRules.time(at) }
}

/// One of them to-dos (`GET /api/todos`). Main sees the whole list on the Mac; an agent sees what is with it.
public struct BoardTodo: Codable, Sendable, Hashable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case open, working, done
        case needsOwner = "needs_owner"
        /// A newer board's word: shown as open, never a list that won't load.
        public init(from decoder: Decoder) throws {
            self = Status(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .open
        }
    }

    /// "run this on Codex or run this on Claude": the code is written there; Tech starts and checks it.
    public enum Runner: String, Codable, Sendable, CaseIterable {
        case claude, codex
        public var name: String { self == .claude ? "Claude" : "Codex" }
        /// The agent that starts it.
        public static let agentId = "qa"
    }

    public let id: String
    public var title: String
    public var notes: String
    /// "2027-01-15", or "".
    public var due: String
    /// The agent this suits best, or "".
    public var suggested: String
    /// Who has it, or "".
    public var agent: String
    public var agentName: String
    /// "claude", "codex" or "". nil from an older board.
    public var runsOn: String?
    public var status: Status
    /// The last word on it, who said it and when.
    public var line: String
    public var lineBy: String
    public var lineAt: String
    public var doneBy: String
    public var doneAt: String
    public var log: [TodoLogLine]

    enum CodingKeys: String, CodingKey {
        case id, title, notes, due, suggested, agent, status, line, log
        case agentName = "agent_name"
        case runsOn = "runs_on"
        case lineBy = "line_by"
        case lineAt = "line_at"
        case doneBy = "done_by"
        case doneAt = "done_at"
    }

    public init(id: String, title: String, notes: String = "", due: String = "", suggested: String = "", agent: String = "",
                agentName: String = "", runsOn: String? = nil, status: Status = .open, line: String = "", lineBy: String = "", lineAt: String = "",
                doneBy: String = "", doneAt: String = "", log: [TodoLogLine] = []) {
        self.id = id; self.title = title; self.notes = notes; self.due = due; self.suggested = suggested; self.agent = agent
        self.agentName = agentName; self.runsOn = runsOn; self.status = status; self.line = line; self.lineBy = lineBy; self.lineAt = lineAt
        self.doneBy = doneBy; self.doneAt = doneAt; self.log = log
    }

    public var runner: Runner? { runsOn.flatMap(Runner.init(rawValue:)) }
    public var lineDate: Date? { BoardFeedRules.time(lineAt) }
    public var doneDate: Date? { BoardFeedRules.time(doneAt) }

    /// The words that go to the agent's chat as their message.
    public func message(note: String, runner: Runner? = nil) -> String {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = ["To-do from my list (\(id)): “\(title)”"]
        if !notes.isEmpty { parts.append(notes) }
        if !due.isEmpty { parts.append("Due \(due).") }
        if !note.isEmpty { parts.append("My note: \(note)") }
        if let runner { parts.append("Run it on \(runner.name).") }
        parts.append("Take this one on. Say how it's going with todo_update (working, needs_owner or done), so I see it on my list. "
            + "This is not an OK to send, publish, merge or pay for anything: ask me for that the usual way.")
        return parts.joined(separator: "\n\n")
    }
}

public struct BoardTodos: Codable, Sendable, Equatable {
    public var todos: [BoardTodo]
    public var done: [BoardTodo]

    public init(todos: [BoardTodo] = [], done: [BoardTodo] = []) { self.todos = todos; self.done = done }

    public var needsHer: [BoardTodo] { todos.filter { $0.status == .needsOwner } }
    public var toDo: [BoardTodo] { todos.filter { $0.status == .open } }
    public var withAgents: [BoardTodo] { todos.filter { $0.status == .working } }

    /// Home's line under the count: what is due next, and how many the agents have.
    public func caption(now: Date = Date(), calendar: Calendar = .current) -> String {
        if todos.isEmpty { return "Nothing on the list" }
        var parts: [String] = []
        if !needsHer.isEmpty { parts.append("\(needsHer.count) need\(needsHer.count == 1 ? "s" : "") you") }
        if let next = todos.first(where: { TodoDue($0.due, now: now, calendar: calendar)?.isSoon == true }),
           let due = TodoDue(next.due, now: now, calendar: calendar) {
            parts.append("\(next.title): \(due.label.prefix(1).lowercased() + due.label.dropFirst())")
        }
        if !withAgents.isEmpty { parts.append("\(withAgents.count) with agents") }
        return parts.isEmpty ? "Swipe one to send it to an agent" : parts.joined(separator: " · ")
    }

    public static let sample = BoardTodos(
        todos: [
            BoardTodo(id: "todo-000000000001", title: "Submit the challenge entry", notes: "Post, video and repo are ready.",
                      due: TodoDue.string(Date().addingTimeInterval(86_400))),
            BoardTodo(id: "todo-000000000002", title: "Finish the club directory", notes: "Clubs first, then fields.", suggested: "qa",
                      agent: "qa", agentName: "Tech", status: .needsOwner, line: "Which city should go first?", lineBy: "Tech",
                      lineAt: "2026-12-22T15:00:00Z",
                      log: [TodoLogLine(at: "2026-12-22T15:00:00Z", by: "Tech", text: "Which city should go first?"),
                            TodoLogLine(at: "2026-12-22T14:00:00Z", by: "Jamie", text: "Sent to Tech")]),
            BoardTodo(id: "todo-000000000003", title: "Refresh the post styles for next year", suggested: "content"),
            BoardTodo(id: "todo-000000000006", title: "Build the sending step", suggested: "qa", runsOn: "codex"),
            BoardTodo(id: "todo-000000000004", title: "List the free audits to offer", suggested: "nbtx", agent: "nbtx", agentName: "NBTX",
                      status: .working, line: "First draft by Friday", lineBy: "NBTX", lineAt: "2026-12-22T13:00:00Z"),
        ],
        done: [BoardTodo(id: "todo-000000000005", title: "Pick the sponsor prices", status: .done, line: "Done", lineBy: "Jamie",
                         doneBy: "Jamie", doneAt: "2026-12-21T20:00:00Z")])
}

/// Talk: what the owner says out loud becomes to-dos, sorted by the Chief of Staff agent.
public enum TodoTalk {
    public static let agentId = "main"
    /// Starts their message, so Main knows what it is for.
    public static let opening = "Talk for my to-do list."

    /// What Main gets in its chat, as their message.
    public static func message(_ said: String) -> String {
        """
        \(opening) I said this out loud, so a word can be misheard:

        \(said.trimmingCharacters(in: .whitespacesAndNewlines))

        Read todo_list, then put each separate thing on it with who fits best. If I said who should do it, or to run it on \
        Claude or Codex, hand it over now. Then tell me in a line or two what you added.
        """
    }
}

/// A to-do's date in everyday words.
public struct TodoDue: Sendable, Equatable {
    public let label: String
    public let isLate: Bool
    /// Late, today or tomorrow.
    public let isSoon: Bool

    public init?(_ due: String, now: Date = Date(), calendar: Calendar = .current) {
        guard let date = Self.date(due, calendar: calendar) else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: date).day ?? 0
        isLate = days < 0
        isSoon = days <= 1
        switch days {
        case 0: label = "Due today"
        case 1: label = "Due tomorrow"
        default:
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: "en_US")
            f.dateFormat = abs(days) > 300 ? "MMM d, yyyy" : "EEE, MMM d"
            label = (days < 0 ? "Late, was due " : "Due ") + f.string(from: date)
        }
    }

    public static func date(_ due: String, calendar: Calendar = .current) -> Date? {
        let parts = due.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    public static func string(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
