import InhoBotCore
import SwiftUI

/// The board's Claude switcher on the phone: which signed-in Claude account runs new jobs in each lane, the Content
/// backup, and each account's usage. The board checks that the chosen account is signed in and changes nothing
/// otherwise; running and saved sessions keep their account.
struct ClaudeAccountsView: View {
    @Environment(AppModel.self) private var app
    @State private var routing: ClaudeRouting?
    @State private var loadError: String?
    @State private var busy: String?
    @State private var notice: String?
    @State private var showSignIn = false
    /// Mock mode: choices kept here (there is no board to change).
    @State private var sample: (content: String, blog: String, pr: String, backup: String?) = ("content", "blog", "blog", "backup")
    @State private var sampleOpenClaw = "pr"
    /// The OpenClaw account the owner picked, waiting for them to confirm the gateway restart.
    @State private var confirmOpenClaw: ClaudeRouting.OpenClaw.Choice?

    var body: some View {
        List {
            if app.digest.signIn == .signedOut {
                Section {
                    Button("Sign in to the Ops board") { showSignIn = true }
                }
            }
            if let loadError {
                Section { Text(loadError).font(.footnote).foregroundStyle(.red) }
            }
            if let routing {
                Section {
                    ForEach(ClaudeRouting.lanes, id: \.role) { lane in
                        laneRow(routing, lane: lane)
                    }
                    if routing.roles["content"] != nil {
                        backupRow(routing)
                    }
                    if let openclaw = routing.openclaw {
                        openclawRow(openclaw)
                    }
                } header: {
                    Text("Who runs new jobs")
                } footer: {
                    if let notice { Text(notice) }
                }
                Section {
                    ForEach(routing.accountsByReset) { account in
                        AccountUsageRow(account: account, lanes: routing.lanes(using: account.id))
                    }
                } header: {
                    Text("Usage")
                } footer: {
                    Text("Checked \(routing.checkedDate.map { $0.formatted(.relative(presentation: .named)) } ?? "never")")
                }
            } else if loadError == nil && app.digest.signIn != .signedOut {
                Section { ProgressView("Loading accounts…").frame(maxWidth: .infinity) }
            }
        }
        .navigationTitle("Claude accounts")
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .alert("Switch OpenClaw bots to \(confirmOpenClaw?.email ?? "")?", isPresented: Binding(
            get: { confirmOpenClaw != nil }, set: { if !$0 { confirmOpenClaw = nil } }
        ), presenting: confirmOpenClaw) { choice in
            Button("Switch") { Task { await switchOpenClaw(to: choice) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The gateway restarts once the bots finish what they’re doing. Open chats start a fresh Claude session and keep their recent history.")
        }
    }

    /// Which login the OpenClaw bots use, account A or account B. Picking one asks first: it restarts the gateway.
    @ViewBuilder
    private func openclawRow(_ openclaw: ClaudeRouting.OpenClaw) -> some View {
        if let error = openclaw.error {
            VStack(alignment: .leading, spacing: 3) {
                Text("OpenClaw bots")
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } else {
            let current = openclaw.choices.contains { $0.id == openclaw.account } ? openclaw.account ?? "" : ""
            choiceRow(title: "OpenClaw bots", hint: busy == "openclaw"
                        ? "Switching… the gateway restarts once the bots finish what they’re doing"
                        : "Slack chats and scheduled bot jobs",
                      now: openclaw.email ?? "Another login", busy: busy == "openclaw", selection: Binding(
                get: { current },
                set: { new in
                    if new != current, let choice = openclaw.choices.first(where: { $0.id == new }) { confirmOpenClaw = choice }
                }
            )) {
                if current.isEmpty { Text(openclaw.email ?? "Another login").tag("") }
                ForEach(openclaw.choices) { choice in
                    Text(choice.email).tag(choice.id)
                }
            }
        }
    }

    private func switchOpenClaw(to choice: ClaudeRouting.OpenClaw.Choice) async {
        busy = "openclaw"
        defer { busy = nil }
        if app.digest.isSample {
            sampleOpenClaw = choice.id
            notice = "OpenClaw bots \u{2192} \(choice.email). Restarting when idle."
            await load()
            return
        }
        guard let client = app.digest.boardClient else { loadError = "Sign in to the Ops board first."; return }
        do {
            let result = try await client.setOpenClawAccount(choice.id)
            notice = !result.changed ? "OpenClaw bots already use \(result.email)."
                : result.restart == "failed" ? "Saved for \(result.email), but the gateway restart did not start. Run a safe gateway restart on the Mac."
                : "OpenClaw bots \u{2192} \(result.email). Restarting when idle."
            loadError = nil
        } catch BoardError.network {
            loadError = "No answer yet. Check again in a minute."
        } catch let error as BoardError {
            loadError = "Not changed: " + DigestModel.describe(error)
        } catch {
            loadError = "Not changed: " + error.localizedDescription
        }
        await load()
    }

    private func laneRow(_ routing: ClaudeRouting, lane: (role: String, name: String, hint: String)) -> some View {
        let current = routing.roles[lane.role]?.accountId
        return choiceRow(title: lane.name, hint: lane.hint, now: routing.roles[lane.role]?.email ?? "Unknown",
                         busy: busy == lane.role, selection: Binding(
            get: { current ?? "" },
            set: { new in if new != current { Task { await change(role: lane.role, to: new, backup: false) } } }
        )) {
            ForEach(routing.accounts) { account in
                Text(account.email).tag(account.id)
            }
        }
    }

    private func backupRow(_ routing: ClaudeRouting) -> some View {
        let primary = routing.roles["content"]?.accountId
        let current = routing.contentBackup?.accountId
        return choiceRow(title: "Content backup", hint: "Used when the primary runs out of quota",
                         now: routing.contentBackup?.email ?? "No backup", busy: busy == "backup", selection: Binding(
            get: { current ?? "" },
            set: { new in if new != (current ?? "") { Task { await change(role: "content", to: new.isEmpty ? nil : new, backup: true) } } }
        )) {
            Text("No backup").tag("")
            ForEach(routing.accounts.filter { $0.id != primary }) { account in
                Text(account.email).tag(account.id)
            }
        }
    }

    /// A lane: its name and what it covers, the account it uses now on its own line, and a menu to pick another.
    private func choiceRow<Options: View>(title: String, hint: String, now: String, busy: Bool,
                                          selection: Binding<String>, @ViewBuilder options: () -> Options) -> some View {
        Menu {
            Picker(title, selection: selection, content: options)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(Color(.label))
                    Text(hint).font(.caption).foregroundStyle(Color(.secondaryLabel))
                    Text(now).font(.subheadline.weight(.medium)).foregroundStyle(Color.accentColor)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if busy {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Color(.tertiaryLabel))
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(self.busy != nil)
        .accessibilityLabel("\(title), now \(now)")
        .accessibilityHint("Choose another account for new jobs")
    }

    private func load() async {
        if app.digest.isSample {
            routing = MockBoardData.claudeRouting(content: sample.content, blog: sample.blog, pr: sample.pr, backup: sample.backup,
                                                  openclaw: sampleOpenClaw)
            loadError = nil
            return
        }
        guard let client = await app.digest.readyClient() else { return }
        do {
            routing = try await client.claudeRouting()
            loadError = nil
        } catch let error as BoardError {
            loadError = DigestModel.describe(error)
            if error == .sessionExpired { await app.digest.refreshSignIn() }
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func change(role: String, to account: String?, backup: Bool) async {
        busy = backup ? "backup" : role
        defer { busy = nil }
        let lane = ClaudeRouting.lanes.first { $0.role == role }?.name ?? role
        if app.digest.isSample {
            switch (role, backup) {
            case (_, true): sample.backup = account
            case ("content", _): sample.content = account ?? sample.content
            case ("blog", _): sample.blog = account ?? sample.blog
            default: sample.pr = account ?? sample.pr
            }
            notice = backup ? (account.map { "Content backup set to \($0)@example.com." } ?? "Content backup turned off.")
                : "\(lane): new jobs go to \(account ?? "")@example.com."
            await load()
            return
        }
        guard let client = app.digest.boardClient else { loadError = "Sign in to the Ops board first."; return }
        do {
            let email = try await client.setClaudeRoute(role: role, account: account, backup: backup)
            notice = backup ? (email.map { "Content backup set to \($0)." } ?? "Content backup turned off.")
                : "\(lane): new jobs go to \(email ?? "the chosen account")."
            loadError = nil
        } catch let error as BoardError {
            loadError = "Not changed: " + DigestModel.describe(error)
        } catch {
            loadError = "Not changed: " + error.localizedDescription
        }
        await load()
    }
}

/// One account's usage, like the board's account card.
private struct AccountUsageRow: View {
    let account: ClaudeRouting.Account
    let lanes: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(account.email).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(account.risk?.label ?? "Unknown")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(riskColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(riskColor)
            }
            if let risk = account.risk, risk.isWarning, let reason = risk.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
            Text(statusLine).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(account.windows.enumerated()), id: \.offset) { _, window in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(window.title ?? "Usage").font(.caption)
                        Spacer()
                        Text("\(window.percent)%").font(.caption.weight(.semibold)).monospacedDigit()
                    }
                    ProgressView(value: Double(window.percent), total: 100)
                        .tint(window.percent >= 85 ? .red : window.percent >= 60 ? .orange : .green)
                    if let reset = window.resetDate {
                        Text("Resets \(reset.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
                            .font(.caption2).foregroundStyle(.secondary)
                    } else if let label = window.resetLabel {
                        Text(label).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 4)
    }

    private var riskColor: Color {
        switch account.risk?.level {
        case "green": .green
        case "yellow": .orange
        case "red": .red
        default: .secondary
        }
    }

    private var statusLine: String {
        var parts = [account.signedIn ? "Signed in" : (account.status ?? "unknown").replacingOccurrences(of: "_", with: " ")]
        if account.stale == true { parts[0] += " · last known" }
        if !lanes.isEmpty { parts.append("runs " + lanes.joined(separator: ", ").lowercased()) }
        if let weekly = account.weeklyReset {
            parts.append("weekly resets \(weekly.formatted(.dateTime.weekday(.abbreviated).hour().minute()))")
        }
        return parts.joined(separator: " · ")
    }
}
