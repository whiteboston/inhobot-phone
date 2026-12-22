import InhoBotCore
import SwiftUI

/// Everything waiting on Jamie's reply: emails, contact forms, notices,
/// social comments and DMs. Swipe left to close, swipe right to mark an
/// email spam; tap one to read it, edit the draft and send.
struct InboxView: View {
    @Environment(AppModel.self) private var app
    @State private var showSignIn = false
    @State private var failure: String?

    private var model: InboxModel { app.inbox }

    var body: some View {
        ZStack {
            if app.digest.signIn == .signedOut {
                ContentUnavailableView {
                    Label("Sign in to the Ops board", systemImage: "person.badge.key")
                } actions: {
                    Button("Sign in") { showSignIn = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                list
            }
        }
        .navigationTitle("Inbox")
        .modifier(UpdatedSubtitle(date: model.lastRefreshed))
        .navigationDestination(for: InboxRoute.self) { route in
            InboxDetailView(entryId: route.id)
        }
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .alert("Couldn't do that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .task {
            if let last = model.lastRefreshed, Date().timeIntervalSince(last) < 30 { return }
            await model.refresh(app: app)
        }
        .onChange(of: app.digest.signIn) { _, _ in
            Task { await model.refresh(app: app) }
        }
    }

    private var list: some View {
        List {
            if let error = model.loadError {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            if model.inbox == nil, model.isLoading {
                Section { ProgressView("Loading…").frame(maxWidth: .infinity) }
            }
            if let inbox = model.inbox, inbox.entries.isEmpty || (model.waiting.isEmpty && model.working.isEmpty) {
                ContentUnavailableView("Nothing waiting", systemImage: "checkmark.circle",
                                       description: Text("No email, form or DM needs your reply."))
                    .listRowBackground(Color.clear)
            }
            if !model.waiting.isEmpty {
                Section {
                    ForEach(model.waiting) { entry in
                        NavigationLink(value: InboxRoute(id: entry.id)) {
                            InboxRow(entry: entry, action: model.actions[entry.id], isNew: app.unread.isNew(entry.id))
                        }
                        .contextMenu {
                            if app.unread.isNew(entry.id) {
                                Button {
                                    app.unread.markSeen(entry.id)
                                } label: {
                                    Label("Mark as read", systemImage: "envelope.open")
                                }
                            } else {
                                Button {
                                    app.unread.markUnseen(entry.id)
                                } label: {
                                    Label("Mark as unread", systemImage: "envelope.badge")
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button {
                                Task { failure = await model.close(entry, app: app) }
                            } label: {
                                Label("Close", systemImage: "checkmark")
                            }
                            .tint(.gray)
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: false) {
                            if entry.canSpam {
                                Button(role: .destructive) {
                                    Task { failure = await model.spam(entry, app: app) }
                                } label: {
                                    Label("Spam", systemImage: "xmark.bin")
                                }
                            }
                        }
                    }
                } header: {
                    Text("Waiting on you · \(model.waiting.count)")
                }
            }
            if !model.working.isEmpty {
                Section("Support is on it") {
                    ForEach(model.working) { entry in
                        NavigationLink(value: InboxRoute(id: entry.id)) {
                            InboxRow(entry: entry, action: model.actions[entry.id])
                        }
                    }
                }
            }
        }
        .refreshable { await model.refresh(app: app) }
    }
}

struct InboxRoute: Hashable {
    let id: String
}

struct InboxRow: View {
    let entry: InboxEntry
    let action: InboxModel.LocalAction?
    /// Not opened yet (unread, so a new email is not missed).
    var isNew = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entry.symbolName)
                .font(.body)
                .foregroundStyle(.tint)
                .frame(width: 24)
                .overlay(alignment: .topLeading) {
                    if isNew {
                        Circle().fill(.blue).frame(width: 10, height: 10).offset(x: -12, y: 2)
                            .accessibilityHidden(true)
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.who).font(.subheadline.weight(isNew ? .bold : .semibold)).lineLimit(1)
                    if isNew {
                        Text("New").font(.caption2.weight(.bold)).foregroundStyle(.blue)
                            .accessibilityLabel("New, not opened yet")
                    }
                    Spacer(minLength: 6)
                    if let date = entry.receivedDate {
                        Text(date.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !entry.title.isEmpty {
                    Text(entry.title).font(.subheadline).lineLimit(2)
                }
                Text(entry.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let action {
                    Label(action.label, systemImage: "hourglass")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                } else if let notSent = entry.notSent {
                    Label("Not sent: \(notSent)", systemImage: "exclamationmark.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else if !entry.draft.isEmpty {
                    Label("Draft ready", systemImage: "text.badge.checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else if !entry.canReply {
                    Text(entry.isFromPerson ? "Read it, then close" : "No reply needed: read it, then close")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

struct InboxDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let entryId: String

    @State private var snapshot: InboxEntry?
    @State private var reply = ""
    @State private var edited = false
    @State private var busy: String?
    @State private var failure: String?
    @State private var confirmSend = false
    @State private var showChange = false

    private var model: InboxModel { app.inbox }
    private var entry: InboxEntry? { model.entry(id: entryId) ?? snapshot }

    var body: some View {
        Group {
            if let entry {
                form(entry)
            } else {
                ContentUnavailableView("No longer waiting", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle(entry?.who ?? "Inbox")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if snapshot == nil, let current = model.entry(id: entryId) {
                snapshot = current
                reply = current.draft
            }
            app.unread.markSeen(entryId)
        }
        .onChange(of: model.entry(id: entryId)?.draft) { _, newDraft in
            // A new draft from Support replaces the text unless the owner edited it.
            if let newDraft, !edited { reply = newDraft }
            if let current = model.entry(id: entryId) { snapshot = current }
        }
        .sheet(isPresented: $showChange) {
            ChangeRequestSheet { note in
                await run("Asking Support…", dismissAfter: false) { await model.requestChange(entry!, note: note, app: app) }
            }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    @ViewBuilder
    private func form(_ entry: InboxEntry) -> some View {
        let action = model.actions[entry.id]
        let thread = entry.thread
        Form {
            if !thread.isEmpty {
                Section {
                    ForEach(Array(thread.enumerated()), id: \.offset) { index, earlier in
                        ThreadEntryView(item: earlier, theirName: entry.who, showSubject: index == 0)
                    }
                } header: {
                    Text(thread.count == 1 ? "Earlier in this thread" : "Earlier in this thread (\(thread.count))")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label(entry.source, systemImage: entry.symbolName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if case .message(let m) = entry, !m.fromEmail.isEmpty {
                        Text(m.fromEmail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let date = entry.receivedDate {
                        Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    if case .message(let m) = entry, !m.subject.isEmpty {
                        Text(m.subject).font(.headline)
                    }
                    Text(entry.body)
                        .font(.body)
                        .textSelection(.enabled)
                }
            } header: {
                if !thread.isEmpty { Text("Latest message") }
            } footer: {
                if case .message(let m) = entry, !(m.why.isEmpty && m.summary.isEmpty) {
                    Text(m.why.isEmpty ? m.summary : m.why)
                }
            }

            if let action {
                Section {
                    Label(action.label, systemImage: "hourglass").foregroundStyle(.orange)
                    ForEach(model.supportReplies(for: entry.id)) { message in
                        Text(message.text).font(.footnote).textSelection(.enabled)
                    }
                } header: {
                    Text("Support")
                }
            } else if let notSent = entry.notSent {
                Section {
                    Label("Not sent: \(notSent)", systemImage: "exclamationmark.circle").foregroundStyle(.red)
                }
            }

            if entry.canReply {
                Section {
                    TextEditor(text: Binding(get: { reply }, set: { reply = $0; edited = $0 != entry.draft }))
                        .frame(minHeight: 160)
                        .font(.body)
                } header: {
                    Text(entry.draft.isEmpty ? "Your reply" : (edited ? "Your reply (edited)" : "Draft reply"))
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if !entry.ending.isEmpty {
                            Text(entry.ending)
                                .font(.footnote)
                                .foregroundStyle(.primary.opacity(0.8))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel("Email ending: \(entry.ending)")
                        }
                    }
                }
                Section {
                    Button {
                        confirmSend = true
                    } label: {
                        Label("Send reply", systemImage: "paperplane.fill")
                    }
                    .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy != nil)
                    .alert("Send this reply to \(entry.who)?", isPresented: $confirmSend) {
                        Button("Send") {
                            Task { await run("Sending…", dismissAfter: true) { await model.send(entry, text: reply, app: app) } }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(String(reply.prefix(300)))
                    }
                    Button {
                        showChange = true
                    } label: {
                        Label("Request change", systemImage: "pencil.and.outline")
                    }
                    .disabled(busy != nil)
                }
            }

            if entry.isAlert {
                Section {
                    Button {
                        Task { await run("Sending to Tech…", dismissAfter: false) { await app.sendToTech(alert: entry) } }
                    } label: {
                        Label(model.alertsSentToTech.contains(entry.id) ? "Send to Tech again" : "Send to Tech",
                              systemImage: "wrench.and.screwdriver")
                    }
                    .disabled(busy != nil)
                    if model.alertsSentToTech.contains(entry.id), let tech = app.agents.first(where: { $0.agentId == AppModel.techAgentId && $0.available }) {
                        Button("Open the Tech chat") { app.router.openChat(tech) }
                    }
                }
            }
            Section {
                Button {
                    Task { await run("Closing…", dismissAfter: true) { await model.close(entry, app: app) } }
                } label: {
                    Label(entry.isAlert ? "Mark done" : (entry.canReply ? "Close, no reply" : "Close"), systemImage: "checkmark.circle")
                }
                .disabled(busy != nil)
                if entry.canSpam {
                    Button(role: .destructive) {
                        Task { await run("Asking Support…", dismissAfter: true) { await model.spam(entry, app: app) } }
                    } label: {
                        Label("Mark spam", systemImage: "xmark.bin")
                    }
                    .disabled(busy != nil)
                    Button(role: .destructive) {
                        Task { await run("Asking Support…", dismissAfter: true) { await model.trash(entry, app: app) } }
                    } label: {
                        Label("Move to trash", systemImage: "trash")
                    }
                    .disabled(busy != nil)
                }
            }

            if let busy {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(busy).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func run(_ label: String, dismissAfter: Bool, _ work: () async -> String?) async {
        busy = label
        let result = await work()
        busy = nil
        if let result {
            failure = result
        } else if dismissAfter {
            dismiss()
        }
    }
}

/// One earlier message of the email thread. Long ones open on tap.
struct ThreadEntryView: View {
    let item: InboxThreadEntry
    let theirName: String
    let showSubject: Bool
    @State private var expanded = false

    private var who: String {
        if item.isOurs { return "You" }
        if item.isQuoted { return "Earlier emails, as quoted in their reply" }
        return theirName
    }

    private var isLong: Bool { item.text.count > 420 || item.text.filter(\.isNewline).count > 7 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.isOurs ? "arrowshape.turn.up.right.fill" : "envelope")
                Text(who).fontWeight(.semibold).lineLimit(1)
                Spacer(minLength: 8)
                if let date = item.date {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .font(.caption)
            .foregroundStyle(item.isOurs ? Color.accentColor : Color.secondary)
            if showSubject, !item.subject.isEmpty {
                Text(item.subject).font(.footnote.weight(.medium))
            }
            Text(item.text)
                .font(.footnote)
                .textSelection(.enabled)
                .lineLimit(expanded || !isLong ? nil : 8)
            if isLong {
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .font(.caption)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ChangeRequestSheet: View {
    @Environment(\.dismiss) private var dismiss
    let submit: (String) async -> Void
    @State private var note = ""
    @State private var working = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your note", text: $note, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focused)
                } header: {
                    Text("What should change?")
                }
            }
            .navigationTitle("Request change")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Ask") {
                            Task {
                                working = true
                                await submit(note)
                                working = false
                                dismiss()
                            }
                        }
                        .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear { focused = true }
    }
}
