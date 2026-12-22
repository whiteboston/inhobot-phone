import InhoBotCore
import SwiftUI

/// Open GitHub PRs and issues: what needs them first, then what Tech and the watcher are on. Swipe left sends one to
/// Tech to unblock it (or answers Go ahead on an issue); swipe right adds their note or decision. Every answer is the
/// board's owner request; Tech applies it on GitHub under the usual review and merge rules.
struct WorkView: View {
    @Environment(AppModel.self) private var app
    @State private var compose: BoardWork.Item?
    @State private var confirmSkip: BoardWork.Item?
    @State private var confirmMerge: BoardWork.Item?
    @State private var busy: Set<String> = []
    @State private var failure: String?
    @State private var notice: String?
    @State private var showSignIn = false

    private var model: WorkModel { app.work }

    var body: some View {
        let groups = model.groups(feed: app.feed)
        List {
            if app.digest.signIn == .signedOut {
                Section {
                    Button("Sign in to the Ops board") { showSignIn = true }
                }
            }
            if let error = model.loadError {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            if let work = model.work {
                Section {
                    summary(groups, work: work)
                } footer: {
                    if let notice { Text(notice) }
                }
                if !groups.needsYou.isEmpty {
                    Section {
                        ForEach(groups.needsYou) { row($0) }
                    } header: {
                        Text("Needs you")
                    }
                }
                if !groups.waiting.isEmpty {
                    Section("Sent, waiting on Tech") {
                        ForEach(groups.waiting) { row($0) }
                    }
                }
                if !groups.working.isEmpty {
                    Section {
                        ForEach(groups.working) { row($0) }
                    } header: {
                        Text("Agents working")
                    }
                }
                if !groups.drafts.isEmpty {
                    Section {
                        DisclosureGroup("Drafts · \(groups.drafts.count)") {
                            ForEach(groups.drafts) { row($0) }
                        }
                    }
                }
                if !groups.parked.isEmpty {
                    Section {
                        DisclosureGroup("Parked on the board · \(groups.parked.count)") {
                            ForEach(groups.parked) { row($0) }
                        }
                    }
                }
            } else if model.loadError == nil && app.digest.signIn != .signedOut {
                Section { ProgressView("Reading GitHub…").frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle("PRs & issues")
        .navigationDestination(for: BoardWork.Item.self) { item in
            WorkDetailView(item: item, compose: $compose, confirmSkip: $confirmSkip, confirmMerge: $confirmMerge,
                           failure: $failure, notice: $notice)
        }
        .refreshable { await model.refresh(app: app, force: true) }
        .task {
            if let last = model.lastRefreshed, Date().timeIntervalSince(last) < 60 { return }
            await model.refresh(app: app)
        }
        .sheet(item: $compose) { item in
            WorkNoteSheet(item: item) { message in notice = message }
        }
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .modifier(WorkConfirmations(confirmSkip: $confirmSkip, confirmMerge: $confirmMerge, failure: $failure, notice: $notice))
    }

    private func summary(_ groups: BoardWorkRules.Groups, work: BoardWork) -> some View {
        let prs = groups.needsYou.filter(\.isPR).count
        let issues = groups.needsYou.count - prs
        let working = groups.working.count + groups.waiting.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if groups.needsYou.isEmpty {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title2)
                    Text("Nothing on GitHub needs you").font(.headline)
                } else {
                    Text("\(groups.needsYou.count)").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(.red)
                    Text(groups.needsYou.count == 1 ? "thing needs you" : "things need you").font(.headline)
                }
            }
            Text("\(prs) PR\(prs == 1 ? "" : "s") ready to merge · \(issues) issue\(issues == 1 ? "" : "s") waiting on you · agents on \(working) more")
                .font(.footnote).foregroundStyle(.secondary)
            Text(readLine(work)).font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func readLine(_ work: BoardWork) -> String {
        var line = "Read from GitHub " + (work.refreshedAt.map { $0.formatted(.relative(presentation: .named)) } ?? "not yet")
        if work.refreshing { line += " · reading again now" }
        if let error = work.error { line += " · last read failed: " + error }
        return line
    }

    private func row(_ item: BoardWork.Item) -> some View {
        NavigationLink(value: item) {
            WorkRow(item: item, answer: model.answerState(item, board: app.feed.board), busy: busy.contains(item.key))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            primarySwipe(item)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                compose = item
            } label: {
                Label(item.wantsReply ? "Reply" : "Add note", systemImage: "square.and.pencil")
            }
            .tint(.orange)
        }
        .contextMenu {
            WorkActionButtons(item: item, compose: $compose, confirmSkip: $confirmSkip, confirmMerge: $confirmMerge) { run in
                Task { await act(item, run) }
            }
        }
    }

    @ViewBuilder
    private func primarySwipe(_ item: BoardWork.Item) -> some View {
        if item.isMergeReady {
            Button {
                confirmMerge = item
            } label: {
                Label("OK to merge", systemImage: "checkmark.circle")
            }
            .tint(.blue)
            Button {
                Task { await act(item) { await app.work.sendToTech(item, app: app) } }
            } label: {
                Label("Tech", systemImage: "wrench.and.screwdriver")
            }
            .tint(.indigo)
        } else if item.wantsReply {
            Button {
                compose = item
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            .tint(.blue)
        } else if item.isPR {
            Button {
                Task { await act(item) { await app.work.sendToTech(item, app: app) } }
            } label: {
                Label("Send to Tech", systemImage: "wrench.and.screwdriver")
            }
            .tint(.blue)
        } else {
            Button {
                Task { await act(item) { await app.work.send(item, answer: "go", note: "", app: app) } }
            } label: {
                Label(item.action == "retry" ? "Try again" : "Go ahead", systemImage: "checkmark")
            }
            .tint(.blue)
        }
    }

    private func act(_ item: BoardWork.Item, _ work: () async -> String?) async {
        guard !busy.contains(item.key) else { return }
        busy.insert(item.key)
        defer { busy.remove(item.key) }
        if let failed = await work() {
            failure = failed
        } else {
            notice = "Sent \(item.shortName) in \(item.repoName) to Tech. Tech checks every 30 minutes; its reply shows on the row."
        }
    }
}

/// The actions on one PR or issue (context menu and detail page).
struct WorkActionButtons: View {
    @Environment(AppModel.self) private var app
    let item: BoardWork.Item
    @Binding var compose: BoardWork.Item?
    @Binding var confirmSkip: BoardWork.Item?
    @Binding var confirmMerge: BoardWork.Item?
    let run: (@escaping () async -> String?) -> Void

    var body: some View {
        if item.isMergeReady {
            Button {
                confirmMerge = item
            } label: {
                Label("OK to merge", systemImage: "checkmark.circle")
            }
        }
        if item.isPR {
            Button {
                run { await app.work.sendToTech(item, app: app) }
            } label: {
                Label("Send to Tech to unblock", systemImage: "wrench.and.screwdriver")
            }
        } else {
            Button {
                run { await app.work.send(item, answer: "go", note: "", app: app) }
            } label: {
                Label(item.action == "retry" ? "Try again" : "Go ahead", systemImage: "checkmark")
            }
            Button {
                run { await app.work.send(item, answer: "check", note: "", app: app) }
            } label: {
                Label("Check first, no PR yet", systemImage: "magnifyingglass")
            }
        }
        Button {
            compose = item
        } label: {
            Label(item.wantsReply ? "Reply with my answer" : "Send with my note", systemImage: "square.and.pencil")
        }
        if !item.isPR {
            Button(role: .destructive) {
                confirmSkip = item
            } label: {
                Label("Won't do", systemImage: "xmark")
            }
        }
        if let url = URL(string: item.url), !item.url.isEmpty {
            Link(destination: url) {
                Label("Open on GitHub", systemImage: "arrow.up.right.square")
            }
        }
    }
}

/// "Won't do" and "OK to merge" ask once before sending.
struct WorkConfirmations: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var confirmSkip: BoardWork.Item?
    @Binding var confirmMerge: BoardWork.Item?
    @Binding var failure: String?
    @Binding var notice: String?

    func body(content: Content) -> some View {
        content
            .alert("Close this issue as not planned?", isPresented: Binding(get: { confirmSkip != nil }, set: { if !$0 { confirmSkip = nil } }),
                   presenting: confirmSkip) { item in
                Button("Yes, close it", role: .destructive) {
                    Task {
                        if let failed = await app.work.send(item, answer: "skip", note: "", app: app) { failure = failed }
                        else { notice = "Tech will close \(item.shortName) in \(item.repoName) with a short note." }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Tech closes it with a short note. You can reopen it on GitHub later.")
            }
            .alert("OK to merge this PR?", isPresented: Binding(get: { confirmMerge != nil }, set: { if !$0 { confirmMerge = nil } }),
                   presenting: confirmMerge) { item in
                Button("OK to merge") {
                    Task {
                        if let failed = await app.work.approveMerge(item, app: app) { failure = failed }
                        else { notice = "Merge OK saved for \(item.shortName) in \(item.repoName). Tech merges it after its checks." }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text("\(item.title)\n\nYour OK is for this exact version. Tech merges it once its checks still pass; a newer version asks you again.")
            }
            .alert("Not sent", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}

struct WorkRow: View {
    let item: BoardWork.Item
    let answer: WorkAnswer?
    let busy: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.isPR ? "arrow.triangle.pull" : "exclamationmark.circle")
                .font(.body.weight(.semibold))
                .foregroundStyle(WorkStatusStyle.color(item.status))
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(subline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Text(item.label.isEmpty ? item.status : item.label)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(tagColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(tagColor)
                    if busy { ProgressView().controlSize(.mini) }
                }
                if let answer {
                    Label(answer.line(), systemImage: WorkStatusStyle.answerSymbol(answer.stage))
                        .font(.caption)
                        .foregroundStyle(answer.stage == .couldNot ? .red : .blue)
                        .lineLimit(2)
                } else if item.asksHer, !item.why.isEmpty {
                    Text(item.why).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Once the owner answered, GitHub's "Needs you" / "Ready to merge" is old news until Tech acts: gray.
    private var tagColor: Color {
        answer != nil && answer?.stage != .couldNot && item.asksHer ? .secondary : WorkStatusStyle.color(item.status)
    }

    private var subline: String {
        var parts = [item.repoName, item.shortName]
        if let updated = item.updatedAt { parts.append(updated.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))) }
        return parts.joined(separator: " · ")
    }
}

enum WorkStatusStyle {
    static func color(_ status: String) -> Color {
        switch status {
        case "merge_ready": .green
        case "needs_you": .red
        case "conflict", "checks_failing", "changes": .orange
        case "reviewing", "checks_running", "blog", "watcher", "pr_ready", "queued": .blue
        default: .secondary
        }
    }

    static func answerSymbol(_ stage: WorkAnswer.Stage) -> String {
        switch stage {
        case .waiting: "paperplane"
        case .working: "hammer"
        case .done: "checkmark.circle"
        case .couldNot: "exclamationmark.triangle"
        }
    }
}

/// One PR or issue in full, with every action.
struct WorkDetailView: View {
    @Environment(AppModel.self) private var app
    let item: BoardWork.Item
    @Binding var compose: BoardWork.Item?
    @Binding var confirmSkip: BoardWork.Item?
    @Binding var confirmMerge: BoardWork.Item?
    @Binding var failure: String?
    @Binding var notice: String?
    @State private var busy = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(item.repoName) · \(item.shortName)").font(.caption).foregroundStyle(.secondary)
                    Text(item.title).font(.headline)
                    Text(item.label).font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(WorkStatusStyle.color(item.status).opacity(0.15), in: Capsule())
                        .foregroundStyle(WorkStatusStyle.color(item.status))
                    if !item.why.isEmpty { Text(item.why).font(.subheadline).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 4)
            }
            if let answer = app.work.answerState(item, board: app.feed.board) {
                Section("Your latest answer") {
                    Label(answer.line(), systemImage: WorkStatusStyle.answerSymbol(answer.stage))
                        .foregroundStyle(answer.stage == .couldNot ? .red : .primary)
                }
            }
            if let comment = item.lastComment {
                Section("Latest comment" + (comment.at.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? "")) {
                    Text(comment.text).font(.subheadline).textSelection(.enabled)
                }
            }
            if !item.description.isEmpty {
                Section(item.isPR ? "What it changes" : "What the issue asks") {
                    Text(item.description).font(.subheadline).textSelection(.enabled)
                }
            }
            Section {
                WorkActionButtons(item: item, compose: $compose, confirmSkip: $confirmSkip, confirmMerge: $confirmMerge) { run in
                    Task {
                        busy = true
                        defer { busy = false }
                        if let failed = await run() { failure = failed }
                        else { notice = "Sent \(item.shortName) in \(item.repoName) to Tech. Tech checks every 30 minutes; its reply shows on the row." }
                    }
                }
                .disabled(busy)
            } footer: {
                Text(item.isPR
                     ? "Tech gets the PR link and your words. Merges still need Claude and Codex approvals and your OK on the exact version."
                     : "Tech gets the issue link and your words, and answers on GitHub.")
            }
        }
        .navigationTitle(item.shortName)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Their own words to Tech: a reply to an issue, a decision, or notes on a PR.
struct WorkNoteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: BoardWork.Item
    let onSent: (String) -> Void
    @State private var note = ""
    @State private var mode = "note"
    @State private var askUnblock = true
    @State private var sending = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(item.title).font(.subheadline.weight(.semibold))
                    if let comment = item.lastComment, item.wantsReply {
                        Text(comment.text).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("\(item.repoName) · \(item.shortName)")
                }
                Section {
                    TextEditor(text: $note)
                        .frame(minHeight: 140)
                        .focused($focused)
                } header: {
                    Text(item.wantsReply ? "Your answer" : "Your note for Tech")
                } footer: {
                    Text("\(note.count)/1000").monospacedDigit()
                }
                if item.isPR {
                    Section {
                        Toggle("Also ask Tech to unblock it", isOn: $askUnblock)
                    } footer: {
                        Text(askUnblock ? "Sends the unblock request (update with main, fix checks and requested changes, finish reviews) with your note."
                                        : "Sends only your note.")
                    }
                } else {
                    Section {
                        Picker("Send as", selection: $mode) {
                            Text("Reply").tag("note")
                            Text("Go ahead").tag("go")
                            Text("Check first").tag("check")
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(mode == "go" ? "Go ahead under your normal rules, with your note."
                             : mode == "check" ? "Look into it first and comment what's causing it; no PR yet."
                             : "Your words only, for the agent waiting on you.")
                    }
                }
                if let failure {
                    Section { Text(failure).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle(item.wantsReply ? "Reply" : "Note to Tech")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : "Send") { Task { await send() } }
                        .disabled(sending || (note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (item.isPR ? !askUnblock : mode == "note")))
                }
            }
            .onAppear { focused = true }
            .onChange(of: note) { _, new in if new.count > 1000 { note = String(new.prefix(1000)) } }
        }
        .presentationDetents([.medium, .large])
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed: String?
        if item.isPR {
            failed = askUnblock ? await app.work.sendToTech(item, extra: trimmed, app: app)
                                : await app.work.send(item, answer: nil, note: trimmed, app: app)
        } else {
            failed = await app.work.send(item, answer: mode == "note" ? nil : mode, note: trimmed, app: app)
        }
        if let failed {
            failure = failed
        } else {
            onSent("Sent \(item.shortName) in \(item.repoName) to Tech with your words. Tech checks every 30 minutes; its reply shows on the row.")
            dismiss()
        }
    }
}
