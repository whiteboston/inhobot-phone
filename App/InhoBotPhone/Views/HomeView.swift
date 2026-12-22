import InhoBotCore
import SwiftUI

/// A quick dashboard: one tile per tab with its count, today's checklist and GitHub. The unread chat and email lists
/// were removed the same day: the tab badges already count them. Tiles show just the title and
/// count, on a soft gradient in each tile's color.
struct HomeView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        // A plain scroll view, not a List: a List section rounds off its own corners and shaved the border off the
        // outer corners of the tile grid.
        ScrollView {
            VStack(spacing: 20) {
                if !app.leads.open.isEmpty { LeadsCard() }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    HomeTile(title: "Chats", count: app.questionsBadgeCount,
                             symbol: "bubble.left.and.bubble.right.fill", tint: .blue) { app.router.tab = .chats }
                    HomeTile(title: "Inbox", count: app.inbox.waiting.count,
                             symbol: "envelope.fill", tint: .purple) { app.router.tab = .inbox }
                    HomeTile(title: "Feed", count: app.feed.badgeCount,
                             symbol: "tray.full.fill", tint: .orange) { app.router.tab = .feed }
                    HomeTile(title: "Errors", count: app.errorsBadgeCount,
                             symbol: "exclamationmark.triangle.fill", tint: .red) { app.router.openDigest(.errors) }
                }

            if let list = app.todos.list { TodoCard(list: list) }

            if let today = app.digest.today {
                let totals = DayDigestPresentation.totals(today)
                HomeRowCard(tint: totals.missed == 0 ? .green : .red) {
                    Button {
                        app.router.openDigest(.today)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: totals.missed == 0 ? "checkmark.seal.fill" : "xmark.seal.fill")
                                .foregroundStyle(totals.missed == 0 ? .green : .red)
                                .font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Today: \(totals.done) of \(totals.due) done").font(.headline).monospacedDigit()
                                Text(todayCaption(totals)).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if app.work.work != nil {
                let needs = app.work.needsCount(feed: app.feed)
                HomeRowCard(tint: needs > 0 ? .purple : .blue) {
                    Button {
                        app.router.openWork()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.triangle.pull")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(needs > 0 ? Color.purple : Color.blue, in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(needs > 0 ? "GitHub: \(needs) need\(needs == 1 ? "s" : "") you" : "GitHub: nothing needs you")
                                    .font(.headline).monospacedDigit()
                                Text(workCaption).font(.footnote).foregroundStyle(.secondary)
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
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Home")
        .task(id: app.digest.signIn) {
            switch app.digest.signIn {
            case .sample, .signedIn: if app.work.work == nil { await app.work.refresh(app: app) }
            default: break
            }
        }
        .refreshable { await refresh() }
        .task(id: app.digest.signIn) {      // open on Home: look again every half minute, so a lead shows without a pull
            while !Task.isCancelled {
                await app.leads.refreshIfStale(app: app)
                await app.todos.refreshIfStale(app: app)
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .task {
            if app.digest.today == nil, app.digest.signIn != .signedOut { await app.digest.loadWeek() }
        }
    }

    private var workCaption: String {
        let groups = app.work.groups(feed: app.feed)
        let prs = groups.needsYou.filter(\.isPR).count
        let issues = groups.needsYou.count - prs
        return "\(prs) PR\(prs == 1 ? "" : "s") to merge · \(issues) issue\(issues == 1 ? "" : "s") · \(groups.working.count + groups.waiting.count) with agents"
    }

    private func todayCaption(_ totals: DayTotals) -> String {
        var parts: [String] = []
        if totals.missed > 0 { parts.append("\(totals.missed) missed") }
        if totals.pending > 0 { parts.append("\(totals.pending) more due later") }
        return parts.isEmpty ? "All checks done" : parts.joined(separator: " · ")
    }

    private func refresh() async {
        async let roster: Void = app.refreshRoster()
        async let inbox: Void = app.inbox.refresh(app: app)
        async let feed: Void = app.feed.refresh(app: app)
        async let ops: Void = app.refreshOps()
        async let digest: Void = app.digest.loadWeek(force: true)
        async let work: Void = app.work.refresh(app: app, withBoard: false)
        async let leads: Void = app.leads.refresh(app: app)
        async let todos: Void = app.todos.refresh(app: app)
        _ = await (roster, inbox, feed, ops, digest, work, leads, todos)
        await app.unread.refresh(app: app)
    }
}

/// One count on the Home dashboard: the icon and the count, the title under them, on a soft gradient in the tile's
/// own color. Tapping it opens that tab.
struct HomeTile: View {
    let title: String
    let count: Int
    let symbol: String
    let tint: Color
    let action: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .topLeading,
                                                   endPoint: .bottomTrailing), in: Circle())
                    Spacer(minLength: 8)
                    Text("\(count)")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(count == 0 ? .secondary : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Text(title).font(.headline)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SoftGradient(tint: tint).clipShape(shape))
            .overlay(TileBorder(shape: shape, tint: tint))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(count)")
        .accessibilityAddTraits(.isButton)
    }
}

/// A full-width Home row (Today, GitHub) on the same soft gradient it had as a list row.
struct HomeRowCard<Content: View>: View {
    let tint: Color
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SoftGradient(tint: tint, strength: 0.6)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)))
    }
}

/// The tile's outline, the same strength on every side. A see-through line over the gradient looked faint at the top
/// left and strong at the bottom right, so the line sits on a solid card-color line first.
struct TileBorder: View {
    let shape: RoundedRectangle
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            shape.strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 1)
            shape.strokeBorder(tint.opacity(scheme == .dark ? 0.6 : 0.5), lineWidth: 1)
        }
    }
}

/// A restrained wash of one color over the card background: stronger at the top left, nearly gone at the bottom
/// right, so text stays readable in light and dark mode.
struct SoftGradient: View {
    let tint: Color
    var strength: Double = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let top = (scheme == .dark ? 0.34 : 0.24) * strength
        let bottom = (scheme == .dark ? 0.10 : 0.05) * strength
        ZStack {
            Color(.secondarySystemGroupedBackground)
            LinearGradient(colors: [tint.opacity(top), tint.opacity(bottom)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}
