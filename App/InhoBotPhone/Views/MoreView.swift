import InhoBotCore
import SwiftUI

/// Pages reached from More (Digest, Claude accounts, the drop folder and Settings live here).
enum MoreRoute: Hashable {
    case digest, work, drop, changes, claude, settings
    /// Them to-do list.
    case todos
    /// One drop folder file (Markdown, text or video), opened from the drop folder.
    case dropFile(DropFile)
    /// Reports agents wrote for them, and one of them (or a problem from Errors).
    case reports
    case report(AgentPost)
}

/// The More tab: the pages the owner opens now and then.
struct MoreView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            Section {
                NavigationLink(value: MoreRoute.todos) {
                    row("To-do", detail: app.todos.list?.caption() ?? "Your list, and who has what", symbol: "checkmark.circle", tint: .cyan)
                }
                NavigationLink(value: MoreRoute.digest) {
                    row("Digest", detail: digestDetail, symbol: "chart.bar.doc.horizontal", tint: .blue, count: app.errorsBadgeCount)
                }
                NavigationLink(value: MoreRoute.reports) {
                    row("Reports", detail: reportsDetail, symbol: "doc.text", tint: .green)
                }
                NavigationLink(value: MoreRoute.work) {
                    row("PRs & issues", detail: workDetail, symbol: "arrow.triangle.pull", tint: .purple, count: workCount)
                }
                NavigationLink(value: MoreRoute.changes) {
                    row("Changes you asked for", detail: changesDetail, symbol: "checklist", tint: .indigo)
                }
                NavigationLink(value: MoreRoute.drop) {
                    row("Drop folder", detail: "Files between you and the agents, on the Mac", symbol: "tray.full.fill", tint: .teal)
                }
                NavigationLink(value: MoreRoute.claude) {
                    row("Claude accounts", detail: "Who runs new jobs, and usage", symbol: "person.fill", tint: .orange)
                }
            }
            Section {
                NavigationLink(value: MoreRoute.settings) {
                    row("Settings", detail: "Face ID, Gateway, board sign-in, alerts", symbol: "gearshape", tint: .gray)
                }
            }
        }
        .navigationTitle("More")
        .task(id: app.digest.signIn) {
            switch app.digest.signIn {
            case .sample, .signedIn: if app.work.work == nil { await app.work.refresh(app: app) }
            default: break
            }
            await app.reports.refreshIfStale(app: app)
            await app.todos.refreshIfStale(app: app)
        }
        .navigationDestination(for: MoreRoute.self) { route in
            switch route {
            case .digest: DigestView()
            case .todos: TodosView()
            case .work: WorkView()
            case .drop: DropFolderView()
            case .changes: ChangesView()
            case .dropFile(let file): DropFileView(file: file)
            case .claude: ClaudeAccountsView()
            case .reports: ReportsView()
            case .report(let post): AgentPostView(post: post)
            case .settings: SettingsView(embedded: true)
            }
        }
    }

    private var workCount: Int { app.work.needsCount(feed: app.feed) }

    private var workDetail: String {
        guard app.work.work != nil else { return "Open PRs and GitHub issues" }
        let count = workCount
        return count > 0 ? "\(count) need\(count == 1 ? "s" : "") your OK or answer" : "Nothing needs you on GitHub"
    }

    private var reportsDetail: String {
        let new = app.reports.newReports
        return new > 0 ? "\(new) new to read" : "The 8 AM brief and agents' reports"
    }

    private var changesDetail: String {
        let open = app.feed.openChangeCount
        return open > 0 ? "\(open) being made or waiting" : "What you asked for on posts, and if it's done"
    }

    private var digestDetail: String {
        let errors = app.errorsBadgeCount
        return errors > 0 ? "Today, this week and \(errors) error\(errors == 1 ? "" : "s")" : "Today, this week and errors"
    }

    private func row(_ title: String, detail: String, symbol: String, tint: Color, count: Int = 0) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if count > 0 {
                Text("\(count)")
                    .font(.caption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7).frame(minWidth: 22, minHeight: 22)
                    .background(.red, in: Capsule())
                    .accessibilityLabel("\(count) waiting")
            }
        }
    }
}
