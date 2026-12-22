import InhoBotCore
import SwiftUI

struct AgentListView: View {
    @Environment(AppModel.self) private var app
    @State private var showNewProject = false

    private var list: ChatListModel { app.chatList }

    var body: some View {
        let rows = rows
        List {
            if ConnectionBanner.needsAction(app) {
                // Pairing or a rejected sign-in needs steps on the Mac: easy to miss behind the dot.
                Section { ConnectionBanner() }
            }
            // One plain list (no "Group" / "Agents" headers, no arrows). Each chat shows its last
            // message and its time; unread chats come first, then newest to oldest.
            Section {
                ForEach(rows) { row in
                    switch row {
                    case .group:
                        NavigationLink(value: GroupChatView.listItem) {
                            pinned(row.key) { GroupChatRow() }
                        }
                        .navigationLinkIndicatorVisibility(.hidden)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) { hideToggle(row.key); pinToggle(row.key) }
                        .contextMenu { pinToggle(row.key); hideToggle(row.key) }
                        .listRowSeparator(.hidden)
                    case .agent(let item) where item.available:
                        NavigationLink(value: item) {
                            pinned(row.key) {
                                AgentRow(item: item, questions: app.questions.pending(for: item.sessionKey).count,
                                         unread: app.unread.badge(for: item.sessionKey),
                                         preview: app.unread.preview(for: item.sessionKey))
                            }
                        }
                        .navigationLinkIndicatorVisibility(.hidden)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            readToggle(item)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) { hideToggle(row.key); pinToggle(row.key) }
                        .contextMenu {
                            readToggle(item)
                            pinToggle(row.key)
                            hideToggle(row.key)
                        }
                        .listRowSeparator(.hidden)
                    case .agent(let item):
                        AgentRow(item: item)
                            .foregroundStyle(.secondary)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            if rows.isEmpty {
                ContentUnavailableView(emptyTitle, systemImage: list.filter.symbolName)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if let error = app.rosterError {
                Section {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(list.filter == .all ? "InhoBot" : list.filter.title)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Show", selection: Binding(get: { list.filter }, set: { list.filter = $0 })) {
                        ForEach(ChatListFilter.allCases) { choice in
                            Label(choice == .hidden && !list.prefs.hidden.isEmpty ? "Hidden (\(list.prefs.hidden.count))" : choice.title,
                                  systemImage: choice.symbolName).tag(choice)
                        }
                    }
                } label: {
                    Image(systemName: list.filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter chats: \(list.filter.title)")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showNewProject = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .accessibilityLabel("New project")
            }
        }
        .sheet(isPresented: $showNewProject) {
            NewProjectSheet { item in app.router.openChat(item) }
        }
        .refreshable {
            await app.refreshRoster()
            await app.refreshProjects()
            await app.unread.refresh(app: app)
        }
        // Counts from the last check show at once; a fresh count only when that one is over 20 s old.
        .task {
            await app.refreshProjects()
            await app.unread.refresh(app: app, ifOlderThan: .seconds(20))
        }
    }

    /// The chats in list order (`ChatListRules`): pinned, then unread, then newest to oldest; agents not on this
    /// Gateway go last.
    private var rows: [ChatListRow] {
        var byKey: [String: ChatListRow] = [:]
        var entries: [ChatListEntry] = []
        if app.group.isAvailable {
            byKey["group"] = .group
            entries.append(ChatListEntry(id: "group", at: app.group.thread.entries.last?.at))
        }
        for item in app.chatItems {
            byKey[item.id] = .agent(item)
            entries.append(ChatListEntry(id: item.id, unread: app.unread.badge(for: item.sessionKey) != nil,
                                         asking: !app.questions.pending(for: item.sessionKey).isEmpty,
                                         isProject: item.project != nil, available: item.available,
                                         at: app.unread.preview(for: item.sessionKey)?.at))
        }
        return ChatListRules.order(entries, prefs: list.prefs, filter: list.filter).compactMap { byKey[$0] }
    }

    private var emptyTitle: String {
        switch list.filter {
        case .all: "Every chat is hidden"
        case .unread: "No new messages"
        case .projects: "No projects yet"
        case .hidden: "No hidden chats"
        }
    }

    private func pinned(_ key: String, @ViewBuilder _ row: () -> some View) -> some View {
        HStack(spacing: 6) {
            if list.prefs.isPinned(key) {
                Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).rotationEffect(.degrees(45))
                    .accessibilityLabel("Pinned")
            }
            row()
        }
    }

    private func pinToggle(_ key: String) -> some View {
        let on = list.prefs.isPinned(key)
        return Button {
            withAnimation { list.togglePin(key) }
        } label: {
            Label(on ? "Unpin" : "Pin", systemImage: on ? "pin.slash" : "pin")
        }
        .tint(.orange)
    }

    private func hideToggle(_ key: String) -> some View {
        let on = list.prefs.isHidden(key)
        return Button {
            withAnimation { list.toggleHidden(key) }
        } label: {
            Label(on ? "Show" : "Hide", systemImage: on ? "eye" : "eye.slash")
        }
        .tint(.gray)
    }

    @ViewBuilder
    private func readToggle(_ item: AgentListItem) -> some View {
        if app.unread.badge(for: item.sessionKey) != nil {
            Button {
                app.unread.markRead(item.sessionKey)
            } label: {
                Label("Mark as read", systemImage: "checkmark.message")
            }
            .tint(.gray)
        } else {
            Button {
                app.unread.markUnread(item.sessionKey)
            } label: {
                Label("Mark as unread", systemImage: "message.badge")
            }
            .tint(.blue)
        }
    }
}

enum ChatListRow: Identifiable {
    case group
    case agent(AgentListItem)

    var id: String {
        switch self {
        case .group: return "group"
        case .agent(let item): return "agent:" + item.id
        }
    }

    /// The id their pins and hidden chats are saved under.
    var key: String {
        switch self {
        case .group: return "group"
        case .agent(let item): return item.id
        }
    }
}

struct AgentRow: View {
    let item: AgentListItem
    var questions = 0
    /// New replies since the owner last read the chat, or a dot when the owner marked it unread.
    var unread: ChatUnreadBadge? = nil
    /// The newest message in the chat, theirs or the agent's.
    var preview: ChatPreview? = nil

    var body: some View {
        HStack(spacing: 12) {
            if item.project != nil {
                ProjectAvatar(size: 40)
            } else {
                AgentAvatar(agentId: item.agentId, symbolName: item.symbolName, size: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(item.displayName).font(.headline)
                    if let project = item.project {
                        // Which agent the project belongs to.
                        Text(project.agentName).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if item.degraded {
                        Text("degraded").font(.caption2).foregroundStyle(.orange)
                    }
                }
                if questions > 0 {
                    Label(questions == 1 ? "Asking you a question" : "Asking you \(questions) questions", systemImage: "questionmark.bubble.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                } else if let preview {
                    Text(preview.fromOwner ? "You: \(preview.text)" : preview.text)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if !item.available {
                    // Just the name; no description line under it.
                    Text("Not on this Gateway")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if let preview {
                    LastMessageTime(date: preview.at, highlighted: unread != nil)
                }
                UnreadBadge(unread: unread)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The time of a chat's last message, as Messages words it ("8:38 PM", "Yesterday", "Tuesday", "12/14/26"). It
/// re-words itself each minute, so "8:38 PM" turns into "Yesterday" after midnight without a refresh.
struct LastMessageTime: View {
    let date: Date
    var highlighted = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(ChatListTime.label(for: date, now: context.date))
                .font(.subheadline)
                .foregroundStyle(highlighted ? Color.blue : Color.secondary)
                .monospacedDigit()
        }
    }
}

struct UnreadBadge: View {
    let unread: ChatUnreadBadge?

    var body: some View {
        switch unread {
        case .count(let n):
            Text(n > 99 ? "99+" : "\(n)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.blue, in: Capsule())
                .accessibilityLabel(n == 1 ? "1 new reply" : "\(n) new replies")
        case .dot:
            Circle().fill(Color.blue).frame(width: 12, height: 12)
                .accessibilityLabel("Marked unread")
        case nil:
            EmptyView()
        }
    }
}

/// Connection status, pairing instructions and attention states (in the status dot's popover, and on Chats
/// when the owner has to act).
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var app

    /// Something only the owner can fix: not set up, pairing to approve on the Mac, or a refused sign-in.
    static func needsAction(_ app: AppModel) -> Bool {
        if app.configurationError != nil { return true }
        switch app.connectionState {
        case .pairingRequired, .needsAttention: return true
        default: return false
        }
    }

    static func color(_ app: AppModel) -> Color {
        if app.configurationError != nil { return .red }
        switch app.connectionState {
        case .connected: return .green
        case .connecting, .waitingToReconnect: return .yellow
        case .pairingRequired, .needsAttention: return .red
        case .idle, .stopped: return .gray
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 10, height: 10)
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(app.settings.mode == .mock ? "MOCK" : "LIVE")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(app.settings.mode == .mock ? Color.orange.opacity(0.2) : Color.blue.opacity(0.15), in: Capsule())
            }
            if let detail {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if showsRetry {
                Button("Try again") { Task { await app.reconnectNow() } }
                    .font(.footnote)
            }
        }
    }

    private var color: Color { Self.color(app) }

    private var title: String { Self.title(app) }

    static func title(_ app: AppModel) -> String {
        if app.configurationError != nil { return "Not configured" }
        switch app.connectionState {
        case .idle: return "Idle"
        case .connecting: return "Connecting…"
        case .connected(let info): return "Connected · OpenClaw \(info.serverVersion)"
        case .waitingToReconnect(let attempt, let delay, _): return "Reconnecting in \(max(1, Int(delay.components.seconds)))s (try \(attempt))"
        case .pairingRequired: return "Approve this iPhone on the Mac"
        case .needsAttention: return "Needs attention"
        case .stopped: return "Stopped"
        }
    }

    private var detail: String? {
        if let error = app.configurationError { return error }
        switch app.connectionState {
        case .waitingToReconnect(_, _, let message):
            return message
        case .pairingRequired(let request):
            let id = request.requestId.map { "openclaw devices approve \($0)" } ?? "openclaw devices list"
            return "Check the device id matches \(request.deviceId.prefix(16))…, then run on the Mac:\n\(id)"
        case .needsAttention(let attention):
            switch attention {
            case .authRejected(let code, let message): return "Gateway rejected the credentials (\(code ?? "auth")): \(message). Re-pair in Settings."
            case .scopeMismatch(let message): return "Device token lacks a requested scope: \(message). Approve the scope upgrade on the Mac."
            case .pairingRejected(let decision): return "Pairing \(decision). Start pairing again from Settings."
            case .deviceAuth(let code, let message): return "Device signature problem (\(code)): \(message)"
            case .protocolMismatch(let message): return message
            case .credentialStore(let message): return "Keychain: \(message)"
            case .handshake(let message): return message
            }
        default:
            return nil
        }
    }

    private var showsRetry: Bool {
        switch app.connectionState {
        case .pairingRequired, .needsAttention, .waitingToReconnect, .idle, .stopped: return true
        default: return false
        }
    }
}

/// An agent's picture: one of the drawn agent characters (flat,
/// Rest pose) on a paper tile: Main = Dot, Content = Bloom, Tech = Cube, Collab = Star, Support = Heart. Any other
/// agent keeps its SF Symbol.
struct AgentAvatar: View {
    let agentId: String
    let symbolName: String
    var size: CGFloat = 40
    /// Blue for chat rows; off in section headings, where the symbol stays gray.
    var tinted = true

    /// Their J. Lane faces (no arms, no background). Every agent on the Gateway has one;
    /// an agent added later gets the spare face until it has its own.
    static func image(for agentId: String) -> UIImage? {
        UIImage(named: "agent-\(agentId)") ?? UIImage(named: "agent-other")
    }

    var body: some View {
        Group {
            if let image = Self.image(for: agentId) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(systemName: symbolName)
                    .font(.system(size: size * 0.5))
                    .foregroundStyle(tinted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A project chat's picture: a folder on a soft tint, so projects stand apart from the agents.
struct ProjectAvatar: View {
    var size: CGFloat = 40

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Color.indigo.opacity(0.15))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "folder.fill")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.indigo)
            }
            .accessibilityHidden(true)
    }
}

/// New project: a name and the agent it belongs to. The Mac makes its own chat and its ~/Drop/Projects folder with
/// PROJECT.md.
struct NewProjectSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onCreated: (AgentListItem) -> Void
    @State private var name = ""
    @State private var agent = ""
    @State private var error: String?
    @State private var saving = false

    private var trimmed: String { name.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.words)
                        .onChange(of: name) { error = nil }
                    Picker("Agent", selection: $agent) {
                        Text("Pick one").tag("")
                        ForEach(app.projectAgents) { a in
                            Text(a.name).tag(a.id)
                        }
                    }
                    .onChange(of: agent) { error = nil }
                }
                if let error {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Create") { Task { await create() } }
                            .tint(.blue)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func create() async {
        guard !trimmed.isEmpty else { error = "Write a name first."; return }
        guard !agent.isEmpty else { error = "Pick the agent for this project."; return }
        saving = true
        defer { saving = false }
        do {
            let item = try await app.createProject(name: trimmed, agent: agent)
            dismiss()
            onCreated(item)
        } catch {
            self.error = AppModel.describe(error)
        }
    }
}
