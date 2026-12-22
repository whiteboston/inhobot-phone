import InhoBotCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(BiometricGate.self) private var gate
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            MainTabView()
                .opacity(gate.isLocked ? 0 : 1)

            if gate.isLocked {
                LockView()
                    .transition(.opacity)
            } else if scenePhase != .active {
                // Hide chat content in the app switcher snapshot.
                Rectangle().fill(.regularMaterial).ignoresSafeArea()
            }
        }
        .animation(.default, value: gate.isLocked)
        .task {
            await app.unlockTapped()
        }
    }
}

struct LockView: View {
    @Environment(AppModel.self) private var app
    @Environment(BiometricGate.self) private var gate

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "lock.shield")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("InhoBot")
                .font(.largeTitle.bold())
            if let error = gate.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            Spacer()
            Button {
                Task { await app.unlockTapped() }
            } label: {
                Label("Unlock with \(gate.biometryName)", systemImage: "faceid")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(gate.isEvaluating)
            .padding(.horizontal, 32)
            .padding(.bottom, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

enum AppTab: String, Hashable {
    case home, chats, feed, inbox, more
}

/// Which tab is showing and which chat is open, so other tabs can jump to a chat.
@MainActor
@Observable
final class AppRouter {
    var tab: AppTab = .home
    /// The lead shown over everything (a tap on Home, or on its alert).
    var openLead: BoardLead?
    var chatPath: [AgentListItem] = []
    var homePath = NavigationPath()
    /// Any page type: a typed path here silently ignored taps on PRs, issues and alerts.
    var morePath = NavigationPath()
    /// The Digest's segment: Today, This week or Errors.
    var digestPeriod: DigestPeriod = .today

    /// The Digest lives under More.
    func openDigest(_ period: DigestPeriod) {
        digestPeriod = period
        morePath = NavigationPath([MoreRoute.digest])
        tab = .more
    }

    func openWork() {
        morePath = NavigationPath([MoreRoute.work])
        tab = .more
    }

    func openTodos() {
        morePath = NavigationPath([MoreRoute.todos])
        tab = .more
    }

    func openChat(_ item: AgentListItem) {
        tab = .chats
        chatPath = [item]
    }
}

/// The bottom tab bar (Liquid Glass on iOS 26 and later, automatically).
struct MainTabView: View {
    @Environment(AppModel.self) private var app

    /// Re-register with the Mac when the board sign-in, the chosen alerts or the token change.
    private var pushSyncKey: String {
        let signedIn: Bool
        if case .signedIn = app.digest.signIn { signedIn = true } else { signedIn = false }
        return "\(signedIn)|\(app.push.kinds.joined(separator: ","))|\(app.push.token ?? "")"
    }

    var body: some View {
        @Bindable var router = app.router
        TabView(selection: $router.tab) {
            Tab("Home", systemImage: "house", value: AppTab.home) {
                NavigationStack(path: $router.homePath) { HomeView().statusDot() }
            }
            .badge(app.leads.open.count)
            Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: AppTab.chats) {
                NavigationStack(path: $router.chatPath) {
                    AgentListView()
                        .statusDot()
                        .navigationDestination(for: AgentListItem.self) { item in
                            if item == GroupChatView.listItem {
                                GroupChatView()
                            } else {
                                ChatView(model: app.chatModel(for: item))
                            }
                        }
                }
            }
            .badge(app.questionsBadgeCount)
            Tab("Feed", systemImage: "tray.full", value: AppTab.feed) {
                NavigationStack { FeedView().statusDot() }
            }
            .badge(app.feed.badgeCount)
            Tab("Inbox", systemImage: "envelope", value: AppTab.inbox) {
                NavigationStack { InboxView().statusDot() }
            }
            .badge(app.inbox.badgeCount)
            Tab("More", systemImage: "ellipsis", value: AppTab.more) {
                NavigationStack(path: $router.morePath) { MoreView().statusDot() }
            }
            .badge(app.moreBadgeCount)
        }
        .modifier(KeepTabBarFull())
        .sheet(item: $router.openLead) { LeadView(lead: $0) }
        .task { await app.preparePush() }
        .task(id: pushSyncKey) { await app.syncPush() }
        .onChange(of: app.inbox.waiting.map(\.id), initial: true) { _, ids in
            app.unread.inboxChanged(ids: ids, loaded: app.inbox.lastRefreshed != nil)
        }
        .onChange(of: app.inbox.lastRefreshed) { _, _ in       // also a first load that found nothing waiting
            app.unread.inboxChanged(ids: app.inbox.waiting.map(\.id), loaded: app.inbox.lastRefreshed != nil)
        }
        .onChange(of: app.appIconCount, initial: true) { _, count in
            Task { await app.unread.updateAppIcon(count: count) }
        }
    }
}

/// The tab bar always shows all five tabs, never shrinking to one button on scroll.
private struct KeepTabBarFull: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.never)
        } else {
            content
        }
    }
}
