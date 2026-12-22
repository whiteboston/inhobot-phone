import InhoBotCore
import SwiftUI

/// The group chat with Chief of Staff (the main agent) and Collab: ask once, both answer, then they reply to each
/// other.
struct GroupChatView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmClear = false
    @FocusState private var typing: Bool

    /// The Chats tab's row for it (the chat path holds agent rows; this one opens the group).
    static let title = "Chief of Staff + Collab"
    static let listItem = AgentListItem(agentId: "group", displayName: title, symbolName: "person.2",
                                        subtitle: "Group chat", sessionKey: nil, available: true, degraded: false)

    var body: some View {
        @Bindable var group = app.group
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if group.thread.entries.isEmpty { intro }
                    ForEach(group.thread.entries) { entry in
                        GroupEntryRow(entry: entry, name: group.name(entry.speaker))
                            .id(entry.id)
                    }
                    ForEach(GroupChat.members.filter { group.answering[$0] != nil }, id: \.self) { id in
                        GroupTypingRow(agentId: id, name: group.name(id), text: ChatMessage.hidingMediaLines(group.answering[id] ?? ""))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture { typing = false }
            .onChange(of: group.thread.entries.count) {
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: group.answering) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
        .safeAreaInset(edge: .bottom) { composer(group) }
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { menu(group) }
        }
        .alert("Clear the group chat?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { Task { await group.clear() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Chief of Staff and Collab start their group chat fresh. Your one-to-one chats with them stay as they are.")
        }
        .task { await group.catchUp() }
    }

    private var intro: some View {
        VStack(spacing: 10) {
            HStack(spacing: -10) {
                ForEach(GroupChat.members, id: \.self) { id in
                    AgentAvatar(agentId: id, symbolName: "person", size: 56)
                }
            }
            if !app.group.isAvailable {
                Text("Chief of Staff and Collab both need to be on the Gateway.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func composer(_ group: GroupChatModel) -> some View {
        @Bindable var group = group
        return VStack(spacing: 6) {
            if let notice = group.notice {
                Text(notice).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message Chief of Staff and Collab", text: $group.draft, axis: .vertical)
                    .focused($typing)
                    .lineLimit(1...6)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                if group.isRunning && group.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        Task { await group.stop() }
                    } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 34))
                    }
                    .accessibilityLabel("Stop")
                } else {
                    Button {
                        group.send()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                    }
                    .disabled(!group.canSend)
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func menu(_ group: GroupChatModel) -> some View {
        @Bindable var group = group
        return Menu {
            Picker(selection: $group.turns) {
                ForEach(Array(GroupChat.turnChoices), id: \.self) { turns in
                    Text(turns == 0 ? "Off: just both answers" : "\(turns) turn\(turns == 1 ? "" : "s")").tag(turns)
                }
            } label: {
                Button {} label: {
                    Text("Back-and-forth")
                    Text(group.turns == 0 ? "Off" : "\(group.turns) turn\(group.turns == 1 ? "" : "s") after both answer")
                    Image(systemName: "arrow.left.arrow.right")
                }
            }
            .pickerStyle(.menu)
            if group.isRunning {
                Button {
                    Task { await group.stop() }
                } label: {
                    Label("Stop both", systemImage: "stop.circle")
                }
            }
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("Clear chat", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Group chat options")
    }
}

/// One message: theirs on the right; an agent's on the left with its face and name.
private struct GroupEntryRow: View {
    let entry: GroupEntry
    let name: String

    var body: some View {
        if entry.isOwner {
            MessageBubble(role: .user, text: entry.text, footnote: nil)
        } else {
            HStack(alignment: .top, spacing: 8) {
                AgentAvatar(agentId: entry.speaker, symbolName: "person", size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    MessageBubble(role: .assistant, text: entry.text, footnote: nil, media: entry.media ?? [])
                }
            }
        }
    }
}

/// An agent still answering: what it has written so far, or "thinking…".
private struct GroupTypingRow: View {
    let agentId: String
    let name: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AgentAvatar(agentId: agentId, symbolName: "person", size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if text.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("thinking…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                } else {
                    MessageBubble(role: .assistant, text: text, footnote: "typing…")
                }
            }
        }
    }
}

/// The Chats tab's row: both faces, and the newest message.
struct GroupChatRow: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                AgentAvatar(agentId: "main", symbolName: "person", size: 34)
                    .offset(x: -8, y: -6)
                AgentAvatar(agentId: "collab", symbolName: "person", size: 34)
                    .offset(x: 6, y: 6)
            }
            .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(GroupChatView.title).font(.headline)
                if let subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if let at = app.group.thread.entries.last?.at {
                    LastMessageTime(date: at)
                }
                if app.group.isRunning {
                    ProgressView()
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// The last message, when there is one (no fixed description line).
    private var subtitle: String? {
        guard let last = app.group.thread.entries.last else { return nil }
        return "\(app.group.name(last.speaker)): \(last.text)"
    }
}
