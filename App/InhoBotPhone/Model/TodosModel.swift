import Foundation
import InhoBotCore
import Observation

/// Them to-do list, kept on the Mac so Main sees the same one.
@MainActor
@Observable
final class TodosModel {
    /// nil until it was read once.
    private(set) var list: BoardTodos?
    private(set) var loadError: String?
    private(set) var lastRefreshed: Date?
    /// What the owner said on Talk, kept until it was sent, so closing the page never loses it.
    var talkDraft = ""
    /// Set while Main turns their words into to-dos: what was on the list before, and when the owner sent it.
    private(set) var talk: (sent: Date, before: Set<String>)?
    @ObservationIgnored private var generation = 0

    func reset() {
        generation += 1
        list = nil
        loadError = nil
        lastRefreshed = nil
        talkDraft = ""
        talk = nil
    }

    func refresh(app: AppModel) async {
        generation += 1
        let mine = generation
        if app.digest.isSample {
            if list == nil { list = .sample }
            lastRefreshed = Date()
            return
        }
        guard let client = await app.digest.readyClient() else { return }
        do {
            let fresh = try await client.todos()
            guard mine == generation else { return }
            list = fresh
            loadError = nil
            lastRefreshed = Date()
        } catch {
            guard mine == generation else { return }
            loadError = Self.describe(error)
        }
    }

    func refreshIfStale(app: AppModel, seconds: TimeInterval = 45) async {
        if let last = lastRefreshed, Date().timeIntervalSince(last) < seconds { return }
        await refresh(app: app)
    }

    /// Every change: nil when the Mac saved it, else what went wrong.
    func add(title: String, notes: String, due: String, app: AppModel) async -> String? {
        await save(app: app) { try await $0.addTodo(title: title, notes: notes, due: due) } sample: { list in
            list.todos.append(BoardTodo(id: "todo-" + UUID().uuidString.prefix(12).lowercased(), title: title, notes: notes, due: due))
        }
    }

    func edit(_ todo: BoardTodo, title: String, notes: String, due: String, app: AppModel) async -> String? {
        await save(app: app) { try await $0.changeTodo(todo.id, "edit", ["title": title, "notes": notes, "due": due]) } sample: { list in
            Self.update(todo.id, in: &list) { $0.title = title; $0.notes = notes; $0.due = due }
        }
    }

    func done(_ todo: BoardTodo, app: AppModel) async -> String? {
        await save(app: app) { try await $0.changeTodo(todo.id, "done") } sample: { list in
            list.todos.removeAll { $0.id == todo.id }
            var finished = todo
            finished.status = .done
            finished.doneBy = "Jamie"
            finished.doneAt = ISO8601DateFormatter().string(from: Date())
            list.done.insert(finished, at: 0)
        }
    }

    func reopen(_ todo: BoardTodo, app: AppModel) async -> String? {
        await save(app: app) { try await $0.changeTodo(todo.id, "reopen") } sample: { list in
            list.done.removeAll { $0.id == todo.id }
            var again = todo
            again.status = todo.agent.isEmpty ? .open : .working
            list.todos.append(again)
        }
    }

    func remove(_ todo: BoardTodo, app: AppModel) async -> String? {
        await save(app: app) { try await $0.changeTodo(todo.id, "remove") } sample: { list in
            list.todos.removeAll { $0.id == todo.id }
            list.done.removeAll { $0.id == todo.id }
        }
    }

    /// Their swipe: the list says who has it first, so the agent can answer on it at once; then their message goes to that
    /// agent's chat. A message that did not go puts the to-do back.
    func send(_ todo: BoardTodo, to agent: String, on runner: BoardTodo.Runner? = nil, note: String, app: AppModel) async -> String? {
        let name = AgentCatalog.displayName(for: agent)
        if let failure = await save(app: app, { try await $0.changeTodo(todo.id, "sent", ["agent": agent, "runs_on": runner?.rawValue ?? ""]) }, sample: { list in
            Self.update(todo.id, in: &list) {
                $0.agent = agent; $0.agentName = name; $0.runsOn = runner?.rawValue; $0.status = .working; $0.line = "Sent to \(name)"; $0.lineBy = "Jamie"
            }
        }) { return failure }
        guard let failure = await app.sendTodo(text: todo.message(note: note, runner: runner), to: agent) else { return nil }
        let undo = await save(app: app, { try await $0.changeTodo(todo.id, "unsend") }, sample: { list in
            Self.update(todo.id, in: &list) { $0.agent = ""; $0.agentName = ""; $0.status = .open; $0.line = "" }
        })
        return "It did not go to \(name): \(failure)" + (undo == nil ? "" : " The list may still say \(name) has it.")
    }

    /// Talk: their words go to Main's chat as their message, and Main puts the to-dos on the list. nil once it went.
    func sendTalk(app: AppModel) async -> String? {
        let said = talkDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return "Say or type something first." }
        if list == nil { await refresh(app: app) }
        let before = Set((list.map { $0.todos + $0.done } ?? []).map(\.id))
        if let failure = await app.sendTodo(text: TodoTalk.message(said), to: TodoTalk.agentId) { return failure }
        talkDraft = ""
        talk = (Date(), before)
        return nil
    }

    /// What Talk put on the list since the owner sent it.
    var talkAdded: [BoardTodo] {
        guard let talk, let list else { return [] }
        return list.todos.filter { !talk.before.contains($0.id) }
    }

    func clearTalk() { talk = nil }

    private func save(app: AppModel, _ change: (BoardClient) async throws -> Void, sample: (inout BoardTodos) -> Void) async -> String? {
        if app.digest.isSample {
            var copy = list ?? .sample
            sample(&copy)
            list = copy
            return nil
        }
        guard let client = await app.digest.readyClient() else { return "Sign in to the Ops board first." }
        do { try await change(client) } catch { return Self.describe(error) }
        await refresh(app: app)
        return nil
    }

    private static func update(_ id: String, in list: inout BoardTodos, _ change: (inout BoardTodo) -> Void) {
        guard let index = list.todos.firstIndex(where: { $0.id == id }) else { return }
        change(&list.todos[index])
    }

    private static func describe(_ error: Error) -> String {
        (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
    }
}
