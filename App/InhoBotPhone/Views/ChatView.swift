import InhoBotCore
import SwiftUI

/// One continuous conversation with one agent.
struct ChatView: View {
    @Environment(AppModel.self) private var app
    @Bindable var model: ChatViewModel
    @State private var voice = VoiceTyping()
    @FocusState private var composerFocused: Bool
    @State private var confirmNewChat = false
    @State private var showFiles = false
    @State private var selection = BubbleSelection()
    private let bottomId = "bottom"

    private var questions: [AgentQuestion] { app.questions.pending(for: model.item.sessionKey) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if model.isLoading && model.messages.isEmpty {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    ForEach(model.messages) { message in
                        if model.isFolded(message) {
                            EmptyView()     // its live reply below shows it, with these notes as steps
                        } else if message.inProgress {
                            WorkingBubble(status: message.text, steps: message.steps)
                        } else if message.role == .assistant && message.transcriptId != nil {
                            // A long press or double tap selects text (with handles), so Reply and
                            // the quick answers moved into the selection menu; a swipe right still replies.
                            MessageBubble(role: message.role, text: message.text, footnote: nil,
                                          quote: message.replyPreview?.text, imageCount: message.imageCount,
                                          media: message.media, menuActions: replyActions(for: message),
                                          onSelecting: { selection.update(message.id, selecting: $0) })
                                .modifier(SwipeToReply(isBlocked: { selection.activeId == message.id }) { reply(to: message) })
                            if !message.steps.isEmpty { ReplySteps(steps: message.steps) }
                        } else {
                            MessageBubble(role: message.role, text: message.text, footnote: nil,
                                          quote: message.replyPreview?.text, imageCount: message.imageCount,
                                          media: message.media)
                        }
                    }
                    ForEach(model.pending) { pending in
                        PendingBubble(message: pending, model: model)
                    }
                    ForEach(model.liveRuns) { run in
                        let steps = model.steps(for: run)
                        let writing = ChatMessage.mightBeSilent(run.shownText) ? "" : run.shownText
                        if stoppedAndSaved(run) {
                            // History already has the text it got to: just say it was stopped.
                            MessageBubble(role: .system, text: "You stopped this reply.", footnote: nil)
                        } else if !run.isTerminal && (!steps.isEmpty || run.shownText != writing) {
                            // Working: one bubble with the latest step, updated in place.
                            if writing.isEmpty, let last = steps.last {
                                WorkingBubble(status: last, steps: Array(steps.dropLast()))
                            } else {
                                WorkingBubble(status: writing, steps: steps)
                            }
                        } else if run.phase == .final && ChatMessage.isSilent(run.shownText) {
                            EmptyView()     // "nothing to say": hidden
                        } else {
                            LiveRunBubble(run: run)
                            if !steps.isEmpty { ReplySteps(steps: steps) }
                        }
                        if run.endedAbnormally && !stoppedAndSaved(run) {
                            Button("Dismiss") { model.dismiss(run) }
                                .font(.footnote)
                                .buttonStyle(.borderless)
                        }
                        if !run.isTerminal, let note = app.questions.answerNotes[run.runId] {
                            MessageBubble(role: .system, text: note, footnote: nil)
                        }
                    }
                    ForEach(questions) { question in
                        QuestionCard(question: question, agentName: model.item.displayName)
                    }
                    if let error = model.loadError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity)
                    }
                    Color.clear.frame(height: 1).id(bottomId)
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .refreshable {
                await model.reload()
                if let service = app.service { await app.questions.refresh(using: service) }
            }
            .onChange(of: scrollSignature) { _, _ in
                withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(bottomId, anchor: .bottom) }
            }
            .onChange(of: model.scrollToBottomRequest) { _, _ in
                proxy.scrollTo(bottomId, anchor: .bottom)
                Task {      // again once the lazy rows have their real heights
                    try? await Task.sleep(for: .milliseconds(300))
                    proxy.scrollTo(bottomId, anchor: .bottom)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            ComposerView(model: model, voice: voice, focused: $composerFocused)
        }
        .navigationTitle(model.item.project.map { "\($0.name) · \($0.agentName)" } ?? model.item.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AgentAvatar(agentId: model.item.agentId, symbolName: model.item.symbolName, size: 26)
                    Text(model.item.displayName).font(.headline)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            // Every chat, not only projects.
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showFiles = true
                } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("Files")
            }
            ToolbarItem(placement: .topBarTrailing) {
                ChatMenu(model: model, confirmNewChat: $confirmNewChat) {
                    model.draft = "/btw "
                    composerFocused = true
                }
            }
        }
        .sheet(isPresented: $showFiles) { ChatFilesSheet(item: model.item) }
        .alert("Start a new chat with \(model.item.displayName)?", isPresented: $confirmNewChat) {
            Button("New chat") { Task { await model.startNewChat() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This chat is archived on the Mac and a fresh one starts. \(model.item.displayName) keeps its rules and memory. Only the phone's chat changes, not Slack.")
        }
        .task {
            app.unread.didRead(model.item.sessionKey, messages: model.messages)
            await model.appear()
        }
        .onChange(of: model.aboutCard?.id, initial: true) { _, card in
            guard card != nil else { return }
            Task {      // opened from a Feed card: ready to type once the chat is on screen
                try? await Task.sleep(for: .milliseconds(500))
                composerFocused = true
            }
        }
        .onChange(of: model.messages.count) { _, _ in
            app.unread.didRead(model.item.sessionKey, messages: model.messages)     // on screen: replies are read as they come
        }
        .onDisappear {
            app.unread.didClose(model.item.sessionKey, messages: model.messages)
            if model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model.aboutCard = nil }     // the owner changed their mind
            Task {
                await voice.reset()
                await model.disappear()
            }
        }
    }

    private func stoppedAndSaved(_ run: LiveRun) -> Bool {
        guard case .aborted = run.phase, !run.shownText.isEmpty else { return false }
        return model.messages.last(where: { $0.role == .assistant })?.text == run.shownText
    }

    private func reply(to message: ChatMessage) {
        model.startReply(to: message)
        composerFocused = true
    }

    /// Reply and the quick answers, at the front of the menu that comes up with a selection (Copy is the system's).
    private func replyActions(for message: ChatMessage) -> [BubbleMenuAction] {
        [BubbleMenuAction(title: "Reply", symbol: "arrowshape.turn.up.left") { reply(to: message) }]
            + ChatViewModel.quickReplies.map { answer in
                BubbleMenuAction(title: "Reply “\(answer)”", symbol: "arrowshape.turn.up.left.fill") {
                    model.startReply(to: message)
                    Task { await model.sendQuickReply(answer) }
                }
            }
    }

    /// Changes whenever content grows, to keep the newest text in view.
    private var scrollSignature: String {
        let liveLength = model.liveRuns.reduce(0) { $0 + $1.text.count }
        return "\(model.messages.count)|\(model.pending.count)|\(model.liveRuns.count)|\(liveLength)|\(questions.count)"
    }
}

/// Swipe an agent message to the right to reply to it.
struct SwipeToReply: ViewModifier {
    /// True while the owner is selecting text in this bubble: a drag then moves the selection handles, not the bubble.
    var isBlocked: () -> Bool = { false }
    let onReply: () -> Void
    @State private var offset: CGFloat = 0
    @State private var armed = false
    private let threshold: CGFloat = 60

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: .leading) {
                Image(systemName: "arrowshape.turn.up.left.circle.fill")
                    .font(.title2)
                    .foregroundStyle(armed ? Color.accentColor : Color.secondary)
                    .opacity(Double(min(1, offset / threshold)))
                    .padding(.leading, 2)
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { value in
                        if isBlocked() {
                            if offset != 0 || armed { armed = false; offset = 0 }
                            return
                        }
                        let dx = value.translation.width
                        guard dx > 0, dx > abs(value.translation.height) * 1.5 else { return }
                        offset = min(dx * 0.8, threshold + 30)
                        if offset >= threshold, !armed { armed = true }
                    }
                    .onEnded { _ in
                        if armed && !isBlocked() { onReply() }
                        armed = false
                        withAnimation(.spring(duration: 0.25)) { offset = 0 }
                    }
            )
            .sensoryFeedback(.impact(weight: .light), trigger: armed) { _, now in now }
            .accessibilityAction(named: "Reply") { onReply() }
    }
}

struct MessageBubble: View {
    let role: ChatMessage.Role
    let text: String
    let footnote: String?
    var quote: String? = nil
    var imageCount = 0
    /// Pictures and files the Gateway serves (shown in the bubble).
    var media: [ChatMedia] = []
    var thumbnails: [Data] = []
    /// Extra selection-menu items (Reply on an agent's message).
    var menuActions: [BubbleMenuAction] = []
    var onSelecting: ((Bool) -> Void)? = nil

    /// Inline Markdown (bold, links, code) with line breaks kept; plain text on failure.
    static func render(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    var body: some View {
        switch role {
        case .system:
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        case .user, .assistant:
            HStack {
                if role == .user { Spacer(minLength: 40) }
                VStack(alignment: role == .user ? .trailing : .leading, spacing: 4) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let quote, !quote.isEmpty {
                            HStack(spacing: 6) {
                                Capsule().frame(width: 3)
                                Text(quote).lineLimit(2).font(.footnote)
                            }
                            .opacity(0.8)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        if !thumbnails.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, data in
                                    if let image = UIImage(data: data) {
                                        Image(uiImage: image)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                }
                            }
                        } else if imageCount > media.filter(\.isImage).count {
                            // Photos history keeps no address for (ones the owner sent): a label.
                            let photos = imageCount - media.filter(\.isImage).count
                            Label(photos == 1 ? "Photo" : "\(photos) photos", systemImage: "photo")
                                .font(.footnote.weight(.semibold))
                        }
                        if !text.isEmpty {
                            BubbleMarkdown(text: text, isUser: role == .user, menuActions: menuActions, onSelecting: onSelecting)
                        }
                        if !media.isEmpty {
                            BubbleMedia(media: media)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(role == .user ? Color.accentColor : Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(role == .user ? Color.white : Color.primary)
                    if let footnote {
                        Text(footnote).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if role == .assistant { Spacer(minLength: 40) }
            }
        }
    }
}

struct PendingBubble: View {
    let message: PendingMessage
    let model: ChatViewModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            MessageBubble(role: .user, text: message.text, footnote: status, quote: message.replyPreview,
                          thumbnails: message.photos.map(\.thumbnail))
                .opacity(message.status == .sending ? 0.6 : 1)
            if case .failed = message.status {
                HStack {
                    Button("Retry") { Task { await model.retry(message) } }
                    Button("Discard", role: .destructive) { model.discard(message) }
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var status: String {
        switch message.status {
        case .sending: return message.photos.isEmpty ? "Sending…" : "Sending photo…"
        case .accepted: return "Sent"
        case .failed(let error): return "Not sent: \(error)"
        }
    }
}

/// A reply still being written once the agent has taken more than one step (one bubble per
/// reply). One status line with the latest step, updated in place; tap to see the earlier steps.
struct WorkingBubble: View {
    let status: String
    let steps: [String]
    @State private var expanded = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 10) {
                    ProgressView().controlSize(.small).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.isEmpty ? "Working…" : MessageBubble.render(Self.latestLine(status)))
                            .font(.subheadline)
                            .lineLimit(2)
                        Text(steps.isEmpty ? "Working…" : "Working · step \(steps.count + 1)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if expanded { ReplySteps.list(steps) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { if !steps.isEmpty { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } }
            .animation(.easeOut(duration: 0.2), value: status)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Working. \(Self.latestLine(status))")
            .accessibilityHint(steps.isEmpty ? "" : "Shows the earlier steps")
            Spacer(minLength: 40)
        }
    }

    /// The last paragraph: what the agent is on now.
    static func latestLine(_ text: String) -> String {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? text
    }
}

/// "N steps" under a finished reply: the notes the agent wrote on the way, hidden until tapped.
struct ReplySteps: View {
    let steps: [String]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(steps.count == 1 ? "1 step" : "\(steps.count) steps")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Hide \(steps.count) steps" : "Show \(steps.count) steps")
            if expanded {
                Self.list(steps)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground).opacity(0.6),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 40)
    }

    static func list(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1).").monospacedDigit().foregroundStyle(.tertiary)
                    Text(MessageBubble.render(step)).foregroundStyle(.secondary)
                }
                .font(.footnote)
                .textSelection(.enabled)
            }
        }
    }
}

struct LiveRunBubble: View {
    let run: LiveRun

    var body: some View {
        switch run.phase {
        case .starting:
            TypingBubble()      // A typing bubble, not "Working (starting model)…"
        case .failed(let message):
            MessageBubble(role: .assistant, text: run.shownText.isEmpty ? "⚠︎ \(message)" : run.shownText, footnote: "Run failed: \(message)")
        case .aborted(let reason):
            MessageBubble(role: .assistant, text: run.shownText.isEmpty ? "Stopped." : run.shownText, footnote: Self.stopNote(reason))
        case .streaming where run.shownText.isEmpty:
            TypingBubble()
        case .streaming, .final:
            MessageBubble(role: .assistant, text: run.shownText.isEmpty ? "…" : run.shownText, footnote: run.phase == .streaming ? "typing…" : nil)
        }
    }

    static func stopNote(_ reason: String?) -> String {
        switch reason {
        case nil, "user", "user_abort", "aborted_by_user": return "Stopped by you"
        case let other?: return "Stopped: \(other)"
        }
    }
}

/// The chat's top-right menu. Each item is one of OpenClaw's own chat commands, sent like a typed message, so it needs
/// no extra permission and works for every agent. They act on the phone's chat with this agent only.
struct ChatMenu: View {
    @Bindable var model: ChatViewModel
    @Binding var confirmNewChat: Bool
    let askOnTheSide: () -> Void

    /// `/think` levels offered here (the agent answers with its model's choices if one isn't supported).
    static let thinking: [(label: String, level: String)] = [
        ("Low", "low"), ("Medium", "medium"), ("High", "high"), ("Max", "max"), ("Default", "default"),
    ]

    var body: some View {
        Menu {
            Section {
                Button {
                    confirmNewChat = true
                } label: {
                    Label("New chat", systemImage: "square.and.pencil")
                }
                Button {
                    run("/compact")
                } label: {
                    Label("Compact", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                if model.isWorking {
                    Button(role: .destructive) {
                        Task { await model.stop() }
                    } label: {
                        Label("Stop reply", systemImage: "stop.circle")
                    }
                }
            }
            Section {
                Button(action: askOnTheSide) {
                    Text("Ask on the side")
                    Text("A quick question that stays out of this chat")
                    Image(systemName: "bubble.left.and.text.bubble.right")
                }
                Menu {
                    ForEach(Self.thinking, id: \.level) { option in
                        Button(option.label) { run("/think " + option.level) }
                    }
                } label: {
                    Label("Thinking", systemImage: "brain")
                }
            }
            Section {
                Button {
                    run("/status")
                } label: {
                    Label("Status & usage", systemImage: "gauge.with.dots.needle.33percent")
                }
                Button {
                    run("/context")
                } label: {
                    Label("How full is this chat", systemImage: "chart.bar.xaxis")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("Chat options")
        }
    }

    private func run(_ command: String) {
        Task { await model.send(text: command) }
    }
}


/// Three dots that rise and fade in turn inside an agent-colored bubble, like Messages.
struct TypingBubble: View {
    var body: some View {
        HStack {
            TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        let wave = (sin((t * 2 * .pi / 1.2) - Double(index) * 0.9) + 1) / 2
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 8, height: 8)
                            .opacity(0.35 + 0.65 * wave)
                            .offset(y: -3 * wave)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Spacer(minLength: 40)
        }
        .accessibilityElement()
        .accessibilityLabel("Typing")
    }
}
