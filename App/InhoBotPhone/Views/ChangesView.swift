import InhoBotCore
import SwiftUI

/// Every send-back and message on a post, grouped by post, with the agent's answer. Tap a post to chat with the agent
/// about it.
struct ChangesView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("changesFilter") private var filter = "Open"

    private var feed: FeedModel { app.feed }

    var body: some View {
        let all = feed.changes
        let open = all.filter(\.status.isOpen)
        let done = all.filter { $0.status == .done }
        let shown = filter == "Open" ? open : filter == "Done" ? done : all
        let posts = ChangeRequests.posts(shown, board: feed.board)
        List {
            Section {
                FeedFilterBar(choices: [("Open", open.count), ("Done", done.count), ("All", all.count)], selected: filter) {
                    filter = $0
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
            }
            if posts.isEmpty && !feed.isLoading {
                ContentUnavailableView(filter == "Open" ? "Nothing being changed" : "No changes yet",
                                       systemImage: "checkmark.circle",
                                       description: Text(filter == "Open" ? "Every change you asked for has an answer." : "Changes you ask for on a post show here."))
                    .listRowBackground(Color.clear)
            }
            ForEach(posts) { post in
                Section {
                    ForEach(post.requests) { request in
                        // A view link, not a value: the Feed's stack opens pages by view, More's by value.
                        NavigationLink {
                            PostChatView(slot: post.slot)
                        } label: {
                            ChangeRow(request: request)
                        }
                    }
                } header: {
                    PostHeader(post: post, today: feed.today)
                }
            }
        }
        .navigationTitle("Changes you asked for")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await feed.refresh(app: app) }
        .task {
            if let last = feed.lastRefreshed, Date().timeIntervalSince(last) < 30 { return }
            await feed.refresh(app: app)
        }
    }
}

private struct PostHeader: View {
    let post: ChangePost
    let today: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(BoardFeedRules.brandName(post.brand).uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text(post.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                if !post.version.isEmpty {
                    Text(post.version).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .textCase(nil)
        }
    }
}

/// One ask: their words, its status and the agent's answer.
struct ChangeRow: View {
    let request: ChangeRequest
    /// Tap to read their note and the agent's answer in full.
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(request.kind == .sendBack ? "Sent back" : "Message")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if request.isRule { RuleTag() }
                Spacer(minLength: 4)
                Text(request.askedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(request.shownText).font(.subheadline).lineLimit(expanded ? nil : 4)
            ChangeProgress(request: request)
            if !request.reply.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.agentName + " replied").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(request.reply)
                        .font(.footnote)
                        .lineLimit(expanded ? nil : 3)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
    }
}

/// Their ask's three steps, Sent → Picked up → Done, ticked as the board records them.
struct ChangeProgress: View {
    let request: ChangeRequest

    private enum Mark { case done, failed, todo }

    private var steps: [(String, Mark)] {
        switch request.status {
        case .waiting: [("Sent", .done), ("Picked up", .todo), ("Done", .todo)]
        case .working: [("Sent", .done), ("Picked up", .done), ("Done", .todo)]
        case .done: [("Sent", .done), ("Picked up", .done), ("Done", .done)]
        case .notDone: [("Sent", .done), ("Picked up", .done), ("Couldn't do it", .failed)]
        case .replaced, .cancelled: []
        }
    }

    private var hint: String? {
        switch request.status {
        case .waiting: "Not picked up yet. The agents check about every 30 minutes."
        case .working:
            request.repliedAt.map { "\(request.agentName) picked it up " + $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) + " and is working on it." }
                ?? "\(request.agentName) is working on it."
        case .done, .notDone:
            request.repliedAt.map { "Finished " + $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) + "." }
        case .replaced, .cancelled: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if steps.isEmpty {
                ChangeStatusPill(status: request.status)
            } else {
                HStack(spacing: 4) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        if index > 0 {
                            Rectangle()
                                .fill(step.1 == .todo ? Color(.systemGray4) : tint(step.1))
                                .frame(width: 14, height: 2)
                        }
                        Label {
                            Text(step.0)
                        } icon: {
                            Image(systemName: symbol(step.1))
                        }
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(step.1 == .todo ? .regular : .semibold))
                        .foregroundStyle(tint(step.1))
                        .fixedSize()
                    }
                }
            }
            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ mark: Mark) -> String {
        switch mark {
        case .done: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .todo: "circle"
        }
    }

    private func tint(_ mark: Mark) -> Color {
        switch mark {
        case .done: .green
        case .failed: .red
        case .todo: .secondary
        }
    }
}

/// Marks a note the owner sent with "Use on all future posts".
struct RuleTag: View {
    var body: some View {
        Label("All future posts", systemImage: "pin.fill")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(.purple)
            .background(Color.purple.opacity(0.12), in: Capsule())
    }
}

struct ChangeStatusPill: View {
    let status: ChangeRequest.Status

    private var tint: Color {
        switch status {
        case .done: .green
        case .working: .blue
        case .waiting: .orange
        case .notDone: .red
        case .replaced, .cancelled: .gray
        }
    }

    private var symbol: String {
        switch status {
        case .done: "checkmark"
        case .working: "hammer.fill"
        case .waiting: "clock"
        case .notDone: "xmark"
        case .replaced: "arrow.triangle.2.circlepath"
        case .cancelled: "minus"
        }
    }

    var body: some View {
        Label(status.label, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

/// The chat about one post: what the owner asked (send-backs and messages), each answer, and a box to ask for more.
struct PostChatView: View {
    @Environment(AppModel.self) private var app
    let slot: String

    var body: some View {
        let thread = ChangeRequests.thread(slot, in: app.feed.changes)
        let post = ChangeRequests.posts(thread, board: app.feed.board).first
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if thread.isEmpty {
                        Text("No messages yet. Say what should change; the agent answers here.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.top, 20)
                    }
                    ForEach(thread) { request in
                        PostChatTurn(request: request)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: thread.count) { _, _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
        }
        .safeAreaInset(edge: .bottom) {
            PostMessageComposer(slot: slot)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
        }
        .navigationTitle(post?.title ?? "Post")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.feed.refresh(app: app) }
    }
}

/// Their ask on the right, the agent's answer (or where it stands) on the left.
struct PostChatTurn: View {
    let request: ChangeRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 6) {
                        if request.isRule { RuleTag() }
                        Text(request.kind == .sendBack ? "You sent it back" : "You")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(request.shownText)
                        .font(.body)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .textSelection(.enabled)
                    Text(request.askedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.agentName).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    ChangeProgress(request: request)
                    Text(answer)
                        .font(.body)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .textSelection(.enabled)
                }
                Spacer(minLength: 48)
            }
        }
    }

    private var answer: String {
        if !request.reply.isEmpty { return request.reply }
        switch request.status {
        case .waiting: return "Not picked up yet. The agents check about every 30 minutes."
        case .working: return "Working on it."
        case .done: return "Done."
        case .notDone: return "Couldn't do it."
        case .replaced: return "Replaced by a later decision of yours."
        case .cancelled: return "You cancelled this."
        }
    }
}

/// Type or say what should change; Send saves it on the board for the agent.
struct PostMessageComposer: View {
    @Environment(AppModel.self) private var app
    let slot: String
    var onSent: (() -> Void)? = nil
    @State private var note = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var voice = VoiceTyping()
    @State private var rule = false

    var body: some View {
        if app.feed.canMessage(slot) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField("What should change?", text: $note, axis: .vertical)
                        .lineLimit(1...6)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    MicButton(voice: voice, text: $note, size: .title2)
                    Button {
                        Task { await send() }
                    } label: {
                        if busy {
                            ProgressView().frame(width: 32, height: 32)
                        } else {
                            Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                        }
                    }
                    .disabled(busy || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
                }
                VoiceStatusLine(voice: voice, text: $note)
                Toggle(isOn: $rule) {
                    Text("Use on all future posts").font(.subheadline)
                }
                .tint(.purple)
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.red)
                }
            }
            .onChange(of: note) { _, newValue in voice.textChanged(newValue) }
            .onDisappear { Task { await voice.reset() } }
        } else {
            Text("This post is no longer on the board, so it can't get new messages.")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func send() async {
        busy = true
        await voice.reset()
        failure = await app.feed.sendMessage(slot: slot, note: ChangeRequest.note(note, rule: rule), app: app)
        busy = false
        if failure == nil {
            note = ""
            rule = false
            onSent?()
        }
    }
}
