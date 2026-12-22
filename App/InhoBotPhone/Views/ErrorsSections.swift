import InhoBotCore
import SwiftUI

/// What's broken or didn't run: scheduled jobs, plus Pitch Planner's health
/// checks and Sentry errors from the Ops board. Swipe left to hand one to Tech.
/// Shown as the Digest's "Errors" segment (Errors merged into
/// the Digest); the Digest owns the sheet, alert and Inbox links.
struct ErrorsSections: View {
    @Environment(AppModel.self) private var app
    @Binding var sendFailure: String?
    @Binding var showSignIn: Bool
    @State private var sending: Set<String> = []
    @State private var showHidden = false

    private var ops: OpsModel { app.ops }
    private var inbox: InboxModel { app.inbox }

    var body: some View {
        if let error = ops.loadError {
            Section {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        }
        if !app.reports.problems.isEmpty {
            // What agents report as broken comes here, not to a chat or Slack.
            Section {
                ForEach(app.reports.problems) { post in
                    problemRow(post)
                }
            } header: {
                Text("From the agents")
            }
        }
        if !inbox.alerts.isEmpty {
            Section {
                ForEach(inbox.alerts) { alert in
                    alertRow(alert)
                }
            } header: {
                Text("Pitch Planner")
            }
        } else if app.digest.signIn == .signedOut {
            Section {
                Button("Sign in to the Ops board to see Pitch Planner errors") { showSignIn = true }
                    .font(.footnote)
            }
        }
        if !ops.visibleProblems.isEmpty {
            Section {
                ForEach(ops.visibleProblems) { problem in
                    row(for: problem)
                }
            } header: {
                Text("Scheduled jobs")
            }
        }
        if !ops.hiddenProblems.isEmpty {
            Section {
                if showHidden {
                    ForEach(ops.hiddenProblems) { problem in
                        ProblemRow(problem: problem, sent: ops.sentToTech.contains(problem.id), sending: false, tech: app.reports.tech("job:" + problem.jobId))
                            .opacity(0.6)
                    }
                    Button("Unhide all") { ops.unhideAll() }
                } else {
                    Button("Show \(ops.hiddenProblems.count) hidden") { showHidden = true }
                }
            }
        }
        if ops.visibleProblems.isEmpty && inbox.alerts.isEmpty && app.reports.problems.isEmpty && ops.loadError == nil && app.digest.signIn != .signedOut {
            Section {
                if ops.lastRefreshed == nil {
                    ProgressView("Checking jobs…").frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView(
                        "Nothing broken",
                        systemImage: "checkmark.seal",
                        description: Text("Every scheduled job ran and delivered its report, and Pitch Planner has no open alerts.")
                    )
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    /// Jobs and Pitch Planner alerts, re-read when older than two minutes.
    static func refreshIfStale(app: AppModel) async {
        let inbox = app.inbox, ops = app.ops
        if inbox.lastRefreshed == nil || Date().timeIntervalSince(inbox.lastRefreshed!) >= 120 {
            await inbox.refresh(app: app)
        }
        await app.reports.refreshIfStale(app: app)
        if let last = ops.lastRefreshed, Date().timeIntervalSince(last) < 120 { return }
        await app.refreshOps()
    }

    static func refresh(app: AppModel) async {
        async let jobs: Void = app.refreshOps()
        async let alerts: Void = app.inbox.refresh(app: app)
        async let posts: Void = app.reports.refresh(app: app)
        _ = await (jobs, alerts, posts)
    }

    @ViewBuilder
    private func row(for problem: JobProblem) -> some View {
        let sent = ops.sentToTech.contains(problem.id)
        ProblemRow(problem: problem, sent: sent, sending: sending.contains(problem.id), tech: app.reports.tech("job:" + problem.jobId))
            .contentShape(Rectangle())
            .onTapGesture {
                if sent, let tech = techItem { app.router.openChat(tech) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    Task { await send(problem) }
                } label: {
                    Label(sent ? "Send again" : "Send to Tech", systemImage: "wrench.and.screwdriver")
                }
                .tint(.blue)
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    ops.hide(problem)
                } label: {
                    Label("Hide", systemImage: "eye.slash")
                }
                .tint(.gray)
            }
            .contextMenu {
                Button {
                    Task { await send(problem) }
                } label: {
                    Label("Send to Tech", systemImage: "wrench.and.screwdriver")
                }
                if sent, let tech = techItem {
                    Button {
                        app.router.openChat(tech)
                    } label: {
                        Label("Open Tech chat", systemImage: "bubble.left")
                    }
                }
                Button {
                    ops.hide(problem)
                } label: {
                    Label("Hide", systemImage: "eye.slash")
                }
            }
    }

    @ViewBuilder
    private func problemRow(_ post: AgentPost) -> some View {
        let sent = app.reports.sentToTech.contains(post.id)
        NavigationLink {
            AgentPostView(post: post)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(post.title).font(.subheadline.weight(.semibold))
                Text([post.agentName, post.date?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if !post.summary.isEmpty { Text(post.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                // Tech picks up new errors by itself and leaves its line here.
                if let status = post.techStatus, !status.isEmpty {
                    TechLine(tech: TechNote(status: status, note: post.techNote ?? ""))
                } else if let tech = app.reports.tech(post.id) {
                    TechLine(tech: tech)
                }
                if sending.contains(post.id) || sent {
                    Label(sending.contains(post.id) ? "Sending…" : "Sent to Tech", systemImage: "wrench.and.screwdriver")
                        .font(.caption.weight(.semibold)).foregroundStyle(.blue)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                Task {
                    guard sending.insert(post.id).inserted else { return }
                    defer { sending.remove(post.id) }
                    if let failure = await app.sendToTech(post) { sendFailure = failure }
                }
            } label: {
                Label(sent ? "Send again" : "Send to Tech", systemImage: "wrench.and.screwdriver")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task {
                    if let failure = await app.reports.close(post, app: app) { sendFailure = failure }
                }
            } label: {
                Label("Done", systemImage: "checkmark")
            }
            .tint(.gray)
        }
    }

    @ViewBuilder
    private func alertRow(_ alert: InboxEntry) -> some View {
        let sent = inbox.alertsSentToTech.contains(alert.id)
        NavigationLink(value: InboxRoute(id: alert.id)) {
            AlertRow(alert: alert, sent: sent, sending: sending.contains(alert.id))
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                Task { await send(alert) }
            } label: {
                Label(sent ? "Send again" : "Send to Tech", systemImage: "wrench.and.screwdriver")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Task {
                    if let failure = await inbox.close(alert, app: app) { sendFailure = failure }
                }
            } label: {
                Label("Done", systemImage: "checkmark")
            }
            .tint(.gray)
        }
    }

    private func send(_ alert: InboxEntry) async {
        guard !sending.contains(alert.id) else { return }
        sending.insert(alert.id)
        defer { sending.remove(alert.id) }
        if let failure = await app.sendToTech(alert: alert) {
            sendFailure = failure
        }
    }

    private var techItem: AgentListItem? {
        app.agents.first { $0.agentId == AppModel.techAgentId && $0.available }
    }

    private func send(_ problem: JobProblem) async {
        guard !sending.contains(problem.id) else { return }
        sending.insert(problem.id)
        defer { sending.remove(problem.id) }
        if let failure = await app.sendToTech(problem) {
            sendFailure = failure
        }
    }

}

struct ProblemRow: View {
    let problem: JobProblem
    let sent: Bool
    let sending: Bool
    var tech: TechNote? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AgentAvatar(agentId: problem.agentId,
                        symbolName: AgentCatalog.entry(for: problem.agentId)?.symbolName ?? "circle.hexagongrid", size: 32, tinted: false)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(color)
                        .background(Circle().fill(Color(.systemBackground)).padding(-2))
                        .offset(x: 5, y: 4)
                }
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(problem.jobName)
                    .font(.headline)
                    .lineLimit(2)
                Text(summaryLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(problem.detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                if sending {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Sending to Tech…").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                } else if let tech {
                    TechLine(tech: tech)
                } else if sent {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Sent to Tech")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var summaryLine: String {
        var parts = [problem.kind.title, AgentCatalog.displayName(for: problem.agentId)]
        if let since = problem.since {
            parts.append(since.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }

    private var symbol: String {
        switch problem.kind {
        case .failed: return "xmark.octagon.fill"
        case .late: return "clock.badge.exclamationmark"
        case .notDelivered: return "envelope.badge"
        }
    }

    private var color: Color {
        switch problem.kind {
        case .failed: return .red
        case .late: return .orange
        case .notDelivered: return .yellow
        }
    }
}

/// One Pitch Planner alert from the Ops board.
struct AlertRow: View {
    let alert: InboxEntry
    let sent: Bool
    let sending: Bool

    private var isSentry: Bool { alert.source.hasPrefix("Sentry") }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isSentry ? "ladybug.fill" : "stethoscope")
                .font(.title3)
                .foregroundStyle(isSentry ? .red : .orange)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.title)
                    .font(.headline)
                    .lineLimit(2)
                Text([alert.source, alert.receivedDate?.formatted(.relative(presentation: .named))].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if alert.body != alert.title, !alert.body.isEmpty {
                    Text(alert.body)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                if sending {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Sending to Tech…").font(.caption)
                    }
                    .foregroundStyle(.secondary)
                } else if sent {
                    Label("Sent to Tech", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// "Updated 3:02 PM" under the title on iOS 26 and later.
struct UpdatedSubtitle: ViewModifier {
    let date: Date?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), let date {
            content.navigationSubtitle("Updated \(date.formatted(date: .omitted, time: .shortened))")
        } else {
            content
        }
    }
}
