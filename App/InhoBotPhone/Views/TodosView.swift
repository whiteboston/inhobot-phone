import InhoBotCore
import SwiftUI

/// Home's to-do row: how many, and what is due next. A tap opens the list.
struct TodoCard: View {
    @Environment(AppModel.self) private var app
    let list: BoardTodos

    private var urgent: Bool { !list.needsHer.isEmpty || list.todos.contains { TodoDue($0.due)?.isSoon == true } }

    var body: some View {
        HomeRowCard(tint: urgent ? .orange : .cyan) {
            Button { app.router.openTodos() } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checklist")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(urgent ? Color.orange : Color.cyan, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("To-do: \(list.todos.count)").font(.headline).monospacedDigit()
                        Text(list.caption()).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Them to-do list. Swipe left to send one to an agent, right (or the circle) when it's done: it leaves the list and
/// stays on the Done page. Talk: the owner says it, Main puts it on the list.
struct TodosView: View {
    @Environment(AppModel.self) private var app
    @State private var sheet: TodoSheet?
    @State private var failure: String?
    @State private var showSignIn = false

    private enum TodoSheet: Identifiable {
        case add, talk, open(BoardTodo), send(BoardTodo)
        var id: String {
            switch self {
            case .add: "add"
            case .talk: "talk"
            case .open(let todo): "open:" + todo.id
            case .send(let todo): "send:" + todo.id
            }
        }
    }

    var body: some View {
        List {
            if app.digest.signIn == .signedOut {
                Section { Button("Sign in to the Ops board") { showSignIn = true } }
            }
            if let error = app.todos.loadError {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            if app.todos.talk != nil { TalkStatusSection() }
            if let list = app.todos.list {
                section("Needs you", list.needsHer)
                section("To do", list.toDo)
                section("With agents", list.withAgents)
                if list.todos.isEmpty {
                    ContentUnavailableView("Nothing to do", systemImage: "checkmark.circle", description: Text("Tap Talk and say what's on your mind."))
                        .listRowBackground(Color.clear)
                }
                if !list.done.isEmpty {
                    Section {
                        NavigationLink { DoneTodosView() } label: {
                            HStack {
                                Label("Done", systemImage: "checkmark.circle")
                                Spacer()
                                Text("\(list.done.count)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            } else if app.todos.loadError == nil && app.digest.signIn != .signedOut {
                ProgressView("Reading the list…").frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .navigationTitle("To-do")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add", systemImage: "plus") { sheet = .add }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button { sheet = .talk } label: {
                Label("Talk", systemImage: "mic.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.blue)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.bar)
            .accessibilityHint("Say what needs doing. Your Chief of Staff puts it on the list.")
        }
        .refreshable { await app.todos.refresh(app: app) }
        .task(id: app.digest.signIn) {
            while !Task.isCancelled {
                // Quicker while Main is putting what the owner said on the list.
                let quick = app.todos.talk != nil
                await app.todos.refreshIfStale(app: app, seconds: quick ? 4 : 15)
                try? await Task.sleep(for: .seconds(quick ? 5 : 20))
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: NavigationStack { TodoEditView(todo: nil) }
            case .talk: NavigationStack { TodoTalkView() }
            case .open(let todo): NavigationStack { TodoDetailView(todo: todo) }
            case .send(let todo): NavigationStack { TodoSendView(todo: todo, isRoot: true) }
            }
        }
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .alert("Not saved", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder
    private func section(_ title: String, _ todos: [BoardTodo]) -> some View {
        if !todos.isEmpty {
            Section(title) {
                ForEach(todos) { todo in
                    TodoRow(todo: todo, onCircle: { run { await app.todos.done(todo, app: app) } }, onOpen: { sheet = .open(todo) },
                            onSend: { sheet = .send(todo) })
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { sheet = .send(todo) } label: { Label("Send", systemImage: "paperplane.fill") }.tint(.blue)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button { run { await app.todos.done(todo, app: app) } } label: { Label("Done", systemImage: "checkmark") }.tint(.green)
                        }
                }
            }
        }
    }

    private func run(_ change: @escaping () async -> String?) {
        Task { failure = await change() }
    }
}

struct TodoRow: View {
    let todo: BoardTodo
    let onCircle: () -> Void
    let onOpen: () -> Void
    /// The "Send to Tech" button of one nobody has yet; nil on the Done page.
    var onSend: (() -> Void)?

    private var isDone: Bool { todo.status == .done }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onCircle) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isDone ? Color.green : Color.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isDone ? "Open it again" : "Mark it done")
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(todo.title)
                        .foregroundStyle(isDone ? Color.secondary : Color.primary)
                        .multilineTextAlignment(.leading)
                    if isDone {
                        if let date = todo.doneDate {
                            Text("\(todo.doneBy), \(date.formatted(date: .abbreviated, time: .omitted))").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else {
                        if let due = TodoDue(todo.due) {
                            Text(due.label).font(.footnote.weight(.semibold))
                                .foregroundStyle(due.isLate ? Color.red : due.isSoon ? Color.orange : Color.secondary)
                        }
                        if !todo.agent.isEmpty {
                            HStack(alignment: .top, spacing: 6) {
                                AgentAvatar(agentId: todo.agent, symbolName: "person", size: 18)
                                Text(agentLine).font(.footnote)
                                    .foregroundStyle(todo.status == .needsOwner ? Color.orange : Color.secondary)
                                    .lineLimit(3)
                            }
                        } else if !todo.line.isEmpty {
                            Text(todo.line).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let onSend, todo.agent.isEmpty, !todo.suggested.isEmpty {
                Button(action: onSend) {
                    HStack(spacing: 5) {
                        AgentAvatar(agentId: todo.suggested, symbolName: "person", size: 18)
                        Text(todo.runner?.name ?? AgentCatalog.displayName(for: todo.suggested)).lineLimit(1)
                        Image(systemName: "arrow.right").imageScale(.small)
                    }
                    .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(.blue)
                .accessibilityLabel("Send to \(todo.runner?.name ?? AgentCatalog.displayName(for: todo.suggested))")
            }
        }
        .padding(.vertical, 2)
    }

    private var agentLine: String {
        let who = todo.agentName + (todo.runner.map { " on \($0.name)" } ?? "")
        return todo.lineBy == "Jamie" || todo.line.isEmpty ? "With \(who)" : "\(who): \(todo.line)"
    }
}

/// Everything the owner checked off, newest first. The circle opens one again.
struct DoneTodosView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var opened: BoardTodo?
    @State private var failure: String?

    private var shown: [BoardTodo] {
        let all = app.todos.list?.done ?? []
        let words = search.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? all : all.filter { ($0.title + " " + $0.notes).localizedCaseInsensitiveContains(words) }
    }

    var body: some View {
        List {
            if let failure { Section { Text(failure).font(.footnote).foregroundStyle(.red) } }
            ForEach(shown) { todo in
                TodoRow(todo: todo, onCircle: { Task { failure = await app.todos.reopen(todo, app: app) } }, onOpen: { opened = todo })
            }
            if shown.isEmpty {
                ContentUnavailableView(search.isEmpty ? "Nothing done yet" : "Nothing found", systemImage: "checkmark.circle")
                    .listRowBackground(Color.clear)
            }
        }
        .searchable(text: $search, prompt: "Search what's done")
        .navigationTitle("Done")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.todos.refresh(app: app) }
        .sheet(item: $opened) { todo in NavigationStack { TodoDetailView(todo: todo) } }
    }
}

/// What Main is doing with what the owner said, then what it put on the list.
struct TalkStatusSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let added = app.todos.talkAdded
        // The first seconds: the run hasn't shown up in the chat yet.
        let working = app.isChiefWorking || (added.isEmpty && Date().timeIntervalSince(app.todos.talk?.sent ?? .distantPast) < 20)
        Section {
            HStack(spacing: 12) {
                if working { ProgressView() } else {
                    Image(systemName: added.isEmpty ? "bubble.left.fill" : "checkmark.circle.fill").foregroundStyle(added.isEmpty ? Color.blue : Color.green)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(working ? "Chief of Staff is adding what you said" : added.isEmpty ? "Chief of Staff answered in the chat" : "Added \(added.count) from what you said")
                    if !added.isEmpty { Text(added.map(\.title).joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                }
                Spacer()
                if !working {
                    Button("Hide", systemImage: "xmark") { app.todos.clearTalk() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                }
            }
            if let chief = app.agents.first(where: { $0.agentId == TodoTalk.agentId && $0.available }) {
                Button { app.router.openChat(chief) } label: { Label("Open the chat", systemImage: "bubble.left.and.bubble.right") }
            }
        }
    }
}

/// Talk: the owner says everything on their mind, Main reads it and puts each thing on the list with who fits best.
struct TodoTalkView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var voice = VoiceTyping()
    @State private var sending = false
    @State private var failure: String?

    private var isEmpty: Bool { app.todos.talkDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        @Bindable var todos = app.todos
        VStack(spacing: 16) {
            TextField("Say everything that needs doing. You can say who should do it, like “run this on Codex” or “give this to Sales”.",
                      text: $todos.talkDraft, axis: .vertical)
                .lineLimit(6...16)
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VoiceStatusLine(voice: voice, text: $todos.talkDraft)
            Button { Task { await voice.toggle($todos.talkDraft) } } label: {
                Image(systemName: voice.isActive ? "stop.fill" : "mic.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 78, height: 78)
                    .background(voice.isActive ? Color.red : Color.blue, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(voice.isActive ? "Stop" : "Talk")
            .sensoryFeedback(.impact(weight: .light), trigger: voice.isActive)
            Spacer(minLength: 0)
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            Button { Task { await send() } } label: {
                Group { if sending { ProgressView() } else { Text("Send to Chief of Staff") } }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.blue)
            .disabled(isEmpty || sending)
        }
        .padding(20)
        .navigationTitle("Talk")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .onChange(of: app.todos.talkDraft) { _, text in voice.textChanged(text) }
        .task { if isEmpty && !voice.isActive { await voice.toggle($todos.talkDraft) } }    // one tap: Talk opens listening
        .onDisappear { Task { await voice.reset() } }
        .interactiveDismissDisabled(sending || voice.isActive)
    }

    private func send() async {
        sending = true
        await voice.reset()
        failure = await app.todos.sendTalk(app: app)
        sending = false
        if failure == nil { dismiss() }
    }
}

/// One to-do: their notes, who has it, what was said, and what the owner can do with it.
struct TodoDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let todo: BoardTodo
    @State private var failure: String?

    /// The newest copy, while the sheet is open.
    private var current: BoardTodo {
        (app.todos.list.map { $0.todos + $0.done } ?? []).first { $0.id == todo.id } ?? todo
    }

    var body: some View {
        let todo = current
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(todo.title).font(.title3.weight(.semibold))
                    if let due = TodoDue(todo.due), todo.status != .done {
                        Text(due.label).font(.footnote.weight(.semibold))
                            .foregroundStyle(due.isLate ? Color.red : due.isSoon ? Color.orange : Color.secondary)
                    }
                }
                .padding(.vertical, 4)
                if !todo.notes.isEmpty { Text(todo.notes).textSelection(.enabled) }
            }
            if todo.status != .done {
                Section {
                    NavigationLink { TodoSendView(todo: todo, isRoot: false, onSent: { dismiss() }) } label: {
                        Label(todo.agent.isEmpty ? "Send to an agent" : "Send to another agent", systemImage: "paperplane")
                    }
                    if let chat = app.agents.first(where: { $0.agentId == todo.agent && $0.available }) {
                        Button {
                            dismiss()
                            app.router.openChat(chat)
                        } label: { Label("Open the \(todo.agentName) chat", systemImage: "bubble.left.and.bubble.right") }
                    }
                    Button { run { await app.todos.done(todo, app: app) } } label: { Label("Done", systemImage: "checkmark.circle") }
                }
            } else {
                Section {
                    Button { run { await app.todos.reopen(todo, app: app) } } label: { Label("Open it again", systemImage: "arrow.uturn.backward") }
                }
            }
            if let failure { Section { Text(failure).font(.footnote).foregroundStyle(.red) } }
            if !todo.log.isEmpty {
                Section("What happened") {
                    ForEach(todo.log, id: \.self) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.text)
                            Text(line.by + (line.date.map { ", " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("To-do")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            if todo.status != .done {
                ToolbarItem(placement: .topBarTrailing) { NavigationLink("Edit") { TodoEditView(todo: todo, onRemoved: { dismiss() }) } }
            }
        }
    }

    private func run(_ change: @escaping () async -> String?) {
        Task {
            failure = await change()
            if failure == nil { dismiss() }
        }
    }
}

/// Which agent takes it, or Claude or Codex (Tech starts those), with an optional note. It goes to that agent's chat as them
/// message.
struct TodoSendView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let todo: BoardTodo
    /// Opened by a swipe (its own sheet) rather than from the to-do.
    let isRoot: Bool
    var onSent: () -> Void = {}
    @State private var note = ""
    @State private var picked: Choice?
    @State private var voice = VoiceTyping()
    @State private var sending = false
    @State private var failure: String?

    private struct Choice: Equatable {
        let agent: String
        var runner: BoardTodo.Runner?
        var name: String { runner?.name ?? AgentCatalog.displayName(for: agent) }
    }

    private var agents: [AgentListItem] {
        let all = app.agents.filter { $0.available && $0.agentId != todo.agent }
        return all.filter { $0.agentId == todo.suggested } + all.filter { $0.agentId != todo.suggested }
    }
    private var techIsHere: Bool { app.agents.contains { $0.agentId == BoardTodo.Runner.agentId && $0.available } }
    /// Their pick, else what fits best.
    private var chosen: Choice? {
        let choice = picked ?? Choice(agent: todo.suggested, runner: todo.agent.isEmpty ? todo.runner : nil)
        let isHere = choice.runner == nil ? agents.contains { $0.agentId == choice.agent } : techIsHere
        return isHere ? choice : nil
    }

    var body: some View {
        List {
            Section {
                Text(todo.title).font(.headline)
                HStack(alignment: .top, spacing: 8) {
                    TextField("Add a note (optional)", text: $note, axis: .vertical).lineLimit(1...6)
                    MicButton(voice: voice, text: $note)
                }
                VoiceStatusLine(voice: voice, text: $note)
            }
            // A coding to-do shows Claude and Codex first; for the rest they sit under the agents.
            if codeFirst { runners }
            agentRows
            if !codeFirst { runners }
        }
        .onChange(of: note) { _, text in voice.textChanged(text) }
        .onDisappear { Task { await voice.reset() } }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if let failure { Text(failure).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                Button { Task { await send() } } label: {
                    Group {
                        if sending { ProgressView() } else { Text(chosen.map { $0.runner == nil ? "Send to \($0.name)" : "Run it on \($0.name)" } ?? "Pick who takes it") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.blue)
                .disabled(chosen == nil || sending)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.bar)
        }
        .navigationTitle("Who takes it?")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isRoot { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .interactiveDismissDisabled(sending)
    }

    private var codeFirst: Bool { todo.suggested == BoardTodo.Runner.agentId || todo.runner != nil }

    private var agentRows: some View {
        Section("Agents") {
            ForEach(agents) { agent in
                let best = agent.agentId == todo.suggested && todo.runner == nil
                row(Choice(agent: agent.agentId), detail: best ? "Best fit" : AgentCatalog.entry(for: agent.agentId)?.blurb ?? "", best: best) {
                    AgentAvatar(agentId: agent.agentId, symbolName: agent.symbolName, size: 34)
                }
            }
            if agents.isEmpty { Text("No agent is available right now.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder
    private var runners: some View {
        if techIsHere {
            Section {
                ForEach(BoardTodo.Runner.allCases, id: \.self) { runner in
                    let best = todo.runner == runner
                    row(Choice(agent: BoardTodo.Runner.agentId, runner: runner), detail: best ? "Best fit" : "For code: sites, apps, tools", best: best) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(runner == .claude ? Color.orange : Color.indigo, in: Circle())
                    }
                }
            } header: { Text("Run it on") } footer: { Text("Tech starts it, checks it and tells you here.") }
        }
    }

    private func row(_ choice: Choice, detail: String, best: Bool, @ViewBuilder icon: () -> some View) -> some View {
        Button { picked = choice } label: {
            HStack(spacing: 12) {
                icon()
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.name).foregroundStyle(Color.primary)
                    Text(detail).font(.caption).foregroundStyle(best ? Color.blue : Color.secondary)
                }
                Spacer()
                if chosen == choice { Image(systemName: "checkmark").foregroundStyle(.blue).fontWeight(.semibold) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen == choice ? .isSelected : [])
    }

    private func send() async {
        guard let chosen else { return }
        sending = true
        await voice.reset()
        failure = await app.todos.send(todo, to: chosen.agent, on: chosen.runner, note: note, app: app)
        sending = false
        if failure == nil {
            dismiss()
            onSent()
        }
    }
}

/// Add one, or change its words and date.
struct TodoEditView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let todo: BoardTodo?
    var onRemoved: () -> Void = {}
    @State private var title: String
    @State private var notes: String
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var saving = false
    @State private var failure: String?
    @State private var confirmRemove = false

    init(todo: BoardTodo?, onRemoved: @escaping () -> Void = {}) {
        self.todo = todo
        self.onRemoved = onRemoved
        let due = todo.flatMap { TodoDue.date($0.due) }
        _title = State(initialValue: todo?.title ?? "")
        _notes = State(initialValue: todo?.notes ?? "")
        _hasDate = State(initialValue: due != nil)
        _date = State(initialValue: due ?? Date())
    }

    var body: some View {
        Form {
            Section {
                TextField("What needs doing?", text: $title, axis: .vertical).lineLimit(1...4)
                TextField("Notes (optional)", text: $notes, axis: .vertical).lineLimit(3...12)
            }
            Section {
                Toggle("Due date", isOn: $hasDate)
                if hasDate { DatePicker("Due", selection: $date, displayedComponents: .date) }
            }
            if let failure { Section { Text(failure).font(.footnote).foregroundStyle(.red) } }
            if todo != nil {
                Section { Button("Remove from the list", role: .destructive) { confirmRemove = true } }
            }
        }
        .navigationTitle(todo == nil ? "New to-do" : "Edit")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if todo == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else {
                    Button("Save") { Task { await save() } }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .alert("Remove this to-do?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { Task { await remove() } }
            Button("Keep it", role: .cancel) {}
        } message: { Text("It leaves the list. An agent that has it is not told to stop.") }
    }

    private func save() async {
        saving = true
        let words = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let due = hasDate ? TodoDue.string(date) : ""
        failure = if let todo {
            await app.todos.edit(todo, title: words, notes: notes, due: due, app: app)
        } else {
            await app.todos.add(title: words, notes: notes, due: due, app: app)
        }
        saving = false
        if failure == nil { dismiss() }
    }

    private func remove() async {
        guard let todo else { return }
        failure = await app.todos.remove(todo, app: app)
        if failure == nil {
            dismiss()
            onRemoved()
        }
    }
}
