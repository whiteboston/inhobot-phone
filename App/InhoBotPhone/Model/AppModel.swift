import Foundation
import InhoBotCore
import Observation
import SwiftUI

/// App-wide state: gate, settings, the Gateway chat service (live or mock),
/// connection state, agent roster and one chat model per agent.
@MainActor
@Observable
final class AppModel {
    static let keychainService = "app.inhobot.phone"
    static let mockEndpoint = try! GatewayEndpoint(string: "wss://gateway.mock.invalid")

    let gate = BiometricGate()
    let ops = OpsModel()
    let digest = DigestModel()
    let inbox = InboxModel()
    let questions = QuestionsModel()
    let feed = FeedModel()
    let work = WorkModel()
    let drop = DropFolderModel()
    let unread = UnreadModel()
    /// Support, for the Inbox tab's commands (not in the chat list).
    private(set) var supportItem: AgentListItem?

    /// Every chat (Support is not one), then the project chats.
    var chatItems: [AgentListItem] { agents + projectItems }
    /// Project chats from the Mac's board (`/api/projects`): one agent and one session each.
    private(set) var projects: [ProjectInfo] = []
    /// The agents a new project can belong to.
    private(set) var projectAgents: [ProjectAgent] = ProjectChats.sampleAgents

    /// A project chat is open to them while the Gateway is (its agent need not have a chat of its own).
    var projectItems: [AgentListItem] {
        let online = agents.contains(where: \.available)
        return projects.map { ProjectChats.listItem($0, available: online) }
    }
    let router = AppRouter()
    let push = PushModel()
    /// Agents' reports and problems.
    let reports = ReportsModel()
    let leads = LeadsModel()
    /// Them to-do list.
    let todos = TodosModel()
    /// Pinned and hidden chats, and the Chats filter.
    let chatList = ChatListModel()
    /// The group chat with Main and Collab.
    let group = GroupChatModel()

    private(set) var settings = AppSettings.load()
    private(set) var connectionState: GatewayConnectionState = .idle
    private(set) var agents: [AgentListItem] = AgentListItem.merge(roster: nil)
    private(set) var rosterError: String?
    private(set) var deviceId: String?
    private(set) var configurationError: String?
    private(set) var hasStoredDeviceToken = false

    @ObservationIgnored private(set) var service: GatewayChatService?
    @ObservationIgnored private var credentials: (any CredentialStore)?
    @ObservationIgnored private var endpoint: GatewayEndpoint?
    @ObservationIgnored private var mockServer: MockGatewayServer?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var chatModels: [String: ChatViewModel] = [:]
    @ObservationIgnored private var wasBackgrounded = false
    /// When the app last went to the background (Face ID grace window).
    @ObservationIgnored private var backgroundedAt: Date?
    /// Tail of the start/stop queue. Lifecycle steps run one at a time, in
    /// call order, so a quick background/foreground can never leave two
    /// clients running or a stopped one marked as current.
    @ObservationIgnored private var lifecycleTail: Task<Void, Never>?

    init() {
        group.app = self
    }

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    // MARK: Lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) async {
        switch phase {
        case .background:
            // Drop the connection; reconnect when the app is back. The gate
            // stays unlocked (keeping its LAContext for Keychain reads) until
            // the "Ask for Face ID" window runs out; a fresh launch always asks.
            wasBackgrounded = true
            backgroundedAt = Date()
            if AppSettings.LockAfter.current == .immediately { gate.lock() }
            await stopService()
        case .active:
            guard wasBackgrounded || gate.isLocked else { break }
            wasBackgrounded = false
            if !gate.isLocked, let since = backgroundedAt,
               Date().timeIntervalSince(since) < AppSettings.LockAfter.current.interval {
                backgroundedAt = nil
                await startService()
                break
            }
            backgroundedAt = nil
            gate.lock()
            if await gate.unlock() { await startService() }
        default:
            break
        }
    }

    func unlockTapped() async {
        if await gate.unlock() { await startService() }
    }

    func applySettings(_ newSettings: AppSettings) async {
        await serialized {
            newSettings.save()
            self.settings = newSettings
            await self.performStop()
            self.chatModels.removeAll()
            self.ops.reset()
            self.inbox.reset()
            self.feed.reset()
            self.work.reset()
            self.drop.reset()
            self.reports.reset()
            self.leads.reset()
            self.todos.reset()
            self.supportItem = nil
            self.projects = []
            self.agents = AgentListItem.merge(roster: nil)
            self.deviceId = nil
            self.hasStoredDeviceToken = false
            await self.performStart()
        }
    }

    private func serialized(_ step: @escaping @MainActor () async -> Void) async {
        let previous = lifecycleTail
        let task = Task { @MainActor in
            await previous?.value
            await step()
        }
        lifecycleTail = task
        await task.value
    }

    // MARK: Service

    func startService() async {
        await serialized { await self.performStart() }
    }

    func stopService() async {
        await serialized { await self.performStop() }
    }

    private func performStart() async {
        guard !gate.isLocked, service == nil else { return }
        configurationError = nil
        let endpoint: GatewayEndpoint
        let transport: any GatewayTransport
        let credentials: any CredentialStore

        switch settings.mode {
        case .mock:
            digest.configure(gatewayURL: nil, keychain: nil, mock: true)
            let server = MockGatewayServer(options: Self.mockOptions())
            mockServer = server
            endpoint = Self.mockEndpoint
            transport = server.makeTransport()
            credentials = InMemoryCredentialStore()
        case .live:
            do {
                endpoint = try GatewayEndpoint(string: settings.gatewayURL)
            } catch {
                configurationError = "Set a wss:// Gateway URL in Settings (Tailscale Serve address)."
                connectionState = .idle
                return
            }
            transport = URLSessionGatewayTransport()
            let holder = gate.contextHolder
            let keychain = KeychainCredentialStore(
                service: Self.keychainService,
                // Same policy as the open gate (.deviceOwnerAuthentication):
                // Face ID, or the passcode when Face ID is unavailable or changed.
                protection: .biometryOrPasscode,
                authenticationContext: { holder.current }
            )
            credentials = keychain
            digest.configure(gatewayURL: settings.gatewayURL, keychain: keychain, mock: false)
        }
        // Last answers first, then a fresh read on every open (no empty screens while it loads).
        feed.loadCached(app: self)
        work.loadCached(app: self)
        Task { await self.refreshBoard() }

        self.endpoint = endpoint
        self.credentials = credentials
        let configuration = GatewayClientConfiguration.iPhoneApp(
            endpoint: endpoint,
            appVersion: appVersion,
            instanceId: settings.instanceId
        )
        let client = GatewayClient(configuration: configuration, transport: transport, credentials: credentials)
        let service = GatewayChatService(client: client)
        self.service = service
        await ChatMediaStore.shared.configure(settings.mode == .mock ? ChatMediaStore.mockFetch(service)
                                                                     : ChatMediaStore.gatewayFetch(service))

        let states = await service.connectionStates()
        stateTask = Task { [weak self] in
            for await state in states {
                self?.connectionStateChanged(state, from: service)
            }
        }
        await questions.attach(to: service)
        await unread.start(app: self, service: service)
        await service.start()
        for model in chatModels.values { await model.attach(to: service) }
    }

    private func performStop() async {
        // Clear the current service first so nothing new binds to the old one
        // while it shuts down.
        let oldService = service
        let oldMock = mockServer
        service = nil
        mockServer = nil
        await ChatMediaStore.shared.configure(nil)
        stateTask?.cancel()
        stateTask = nil
        connectionState = .idle
        for model in chatModels.values { await model.detach() }
        questions.reset()
        unread.stop()
        if let oldService { await oldService.stop() }
        if let oldMock { await oldMock.shutdown() }
    }

    /// The board's checklist, PRs & issues and cards. The board doesn't go through the Gateway, so this runs on every
    /// open rather than waiting for the Gateway connection.
    func refreshBoard() async {
        await digest.loadWeek()
        async let cards: Void = feed.refresh(app: self)
        async let github: Void = work.refresh(app: self, withBoard: false)
        _ = await (cards, github)
    }

    func reconnectNow() async {
        if let service {
            await service.reconnectNow()
        } else {
            await startService()
        }
    }

    private func connectionStateChanged(_ state: GatewayConnectionState, from source: GatewayChatService) {
        // Ignore a late update from a service that has been replaced.
        guard service === source else { return }
        connectionState = state
        // Refresh off the state loop so the banner never waits on a request.
        switch state {
        case .connected:
            Task { await self.refreshCredentialInfo() }
            Task { await self.refreshOps() }
            Task { await self.leads.refresh(app: self) }
            Task { await self.todos.refresh(app: self) }
            Task { await self.inbox.refresh(app: self) }
            Task { await self.questions.refresh(using: source) }
            Task {
                await self.refreshRoster()
                await self.unread.refresh(app: self)
            }
        case .pairingRequired, .needsAttention:
            Task { await self.refreshCredentialInfo() }
        default:
            break
        }
    }

    func refreshRoster() async {
        guard let service else { return }
        do {
            let roster = try await service.loadRoster()
            guard self.service === service else { return }
            agents = AgentListItem.merge(roster: roster)
            supportItem = AgentListItem.merge(catalog: [AgentCatalog.support], roster: roster).first
            rosterError = nil
        } catch {
            guard self.service === service else { return }
            rosterError = "Could not load agents: \(Self.describe(error))"
        }
    }

    // MARK: Projects

    /// The project chats from the Mac (sample ones in Mock mode). Keeps the last list when the board can't answer.
    func refreshProjects() async {
        if digest.isSample {
            if projects.isEmpty { projects = ProjectChats.samples }
            return
        }
        guard let board = signedInBoard, let list = try? await board.projects() else { return }
        projects = list.projects
        if !list.agents.isEmpty { projectAgents = list.agents }
    }

    /// A new project chat with the agent the owner picked. Returns its chat row.
    func createProject(name: String, agent: String) async throws -> AgentListItem {
        let project: ProjectInfo
        if digest.isSample {
            let id = name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
            let agentName = projectAgents.first { $0.id == agent }?.name ?? agent
            project = ProjectInfo(id: id, name: name, agent: agent, agentName: agentName, folder: "Projects/" + name,
                                  sessionKey: "agent:\(agent):direct:inhobot-phone-project-\(id)")
        } else {
            guard let board = signedInBoard else { throw BoardError.refused("Sign in to the board first (More > Settings).") }
            project = try await board.createProject(name: name, agent: agent)
        }
        projects.removeAll { $0.id == project.id }
        projects.append(project)
        return ProjectChats.listItem(project, available: agents.contains(where: \.available))
    }

    // MARK: Push alerts

    /// The board client, only while the owner is signed in to the real board (not Mock mode's sample).
    private var signedInBoard: BoardClient? {
        if case .signedIn = digest.signIn { return digest.boardClient }
        return nil
    }

    /// Asks for alert permission if it was never asked, then for this iPhone's push token.
    func preparePush() async {
        await unread.refreshNotificationStatus()
        if unread.notificationStatus == .notDetermined {
            _ = await unread.requestNotifications()
        }
        switch unread.notificationStatus {
        case .authorized, .provisional, .ephemeral: push.requestToken()
        default: break
        }
    }

    func pushTokenArrived(_ token: Data) {
        push.didReceive(token: token)
        Task { await syncPush() }
    }

    /// Tells the Mac this iPhone's token and chosen alerts (after sign-in, a toggle, or a new token).
    func syncPush() async {
        await push.register(with: signedInBoard)
    }

    func sendTestPush() async -> String {
        await push.sendTest(with: signedInBoard)
    }

    /// A tapped alert: open that agent's chat, or the Inbox.
    func openPushRoute(_ route: [String: String]) {
        switch route["tab"] {
        case "chats":
            if let key = route["sessionKey"], let item = chatItems.first(where: { $0.sessionKey == key }) {
                router.openChat(item)
            } else if let id = route["agentId"], let item = chatItems.first(where: { $0.agentId == id && $0.project == nil }) {
                router.openChat(item)
            } else {
                router.tab = .chats
            }
        case "inbox": router.tab = .inbox
        case "home":
            router.tab = .home
            if let id = route["lead"] {
                Task {      // an alert for a lead: read it from the Mac and open it
                    await leads.refresh(app: self)
                    router.openLead = leads.open.first { $0.id == id }
                }
            }
        default: break
        }
    }

    /// No banner for a reply in the chat already on screen.
    func shouldShowPush(_ route: [String: String]) -> Bool {
        guard route["tab"] == "chats", let id = route["agentId"] else { return true }
        guard router.tab == .chats, let open = router.chatPath.last else { return true }
        if let key = route["sessionKey"] { return open.sessionKey != key }
        return !(open.agentId == id && open.project == nil)
    }

    func chatModel(for item: AgentListItem) -> ChatViewModel {
        let (model, isNew) = existingOrNewChatModel(for: item)
        if isNew, let service {
            Task {
                guard self.service === service else { return }
                await model.attach(to: service)
            }
        }
        return model
    }

    private func existingOrNewChatModel(for item: AgentListItem) -> (ChatViewModel, isNew: Bool) {
        if let existing = chatModels[item.id], existing.item.sessionKey == item.sessionKey {
            return (existing, false)
        }
        let model = ChatViewModel(item: item)
        chatModels[item.id] = model
        return (model, true)
    }

    // MARK: Job health (Digest and Errors tabs)

    func refreshOps() async {
        guard let service else { return }
        await ops.refresh(using: service)
    }

    /// The agent the Errors tab hands broken things to.
    static let techAgentId = "qa"

    /// Sends a problem to Tech's chat in the app, where the message and the
    /// reply show up. Returns the failure reason, or nil once accepted.
    func sendToTech(_ problem: JobProblem) async -> String? {
        let text = JobHealth.techMessage(
            for: problem,
            agentName: AgentCatalog.displayName(for: problem.agentId),
            formatter: Self.techMessageDates
        )
        let failure = await sendToTech(text: text)
        if failure == nil { ops.markSentToTech(problem) }
        return failure
    }

    /// A Pitch Planner health alert or Sentry error from the Errors tab.
    func sendToTech(alert: InboxEntry) async -> String? {
        let failure = await sendToTech(text: alert.techMessage(formatter: Self.techMessageDates))
        if failure == nil { inbox.markAlertSentToTech(alert) }
        return failure
    }

    /// The app's own agent sessions: every chat, and Support's Inbox session (its rare questions show in the Feed).
    var appSessionKeys: Set<String> {
        Set((chatItems + [supportItem].compactMap { $0 }).compactMap(\.sessionKey))
    }

    /// Chats tab badge: agent questions waiting on them plus new agent replies (a chat counter).
    var questionsBadgeCount: Int { questions.count(in: appSessionKeys) + unread.chatsTotal(in: chatSessionKeys) }

    /// The four agent chats (unread counts; Support's chat lives in the Inbox tab). A chat the owner hid doesn't count; a
    /// question in it still does.
    var chatSessionKeys: Set<String> {
        Set(chatItems.filter { $0.available && !chatList.prefs.isHidden($0.id) }.compactMap(\.sessionKey))
    }

    /// The app icon number: new chat replies, questions and new emails.
    var appIconCount: Int {
        leads.open.count + questionsBadgeCount + unread.newInboxCount(in: inbox.waiting.filter { !$0.isAlert }.map(\.id))
    }

    /// Errors tab badge: broken jobs and Pitch Planner alerts not yet sent to Tech.
    var errorsBadgeCount: Int {
        let jobs = ops.visibleProblems.filter { !ops.sentToTech.contains($0.id) && reports.isHers("job:" + $0.jobId) }.count
        return jobs + inbox.alertBadgeCount + reports.problemCount
    }
    /// The More tab: errors plus PRs and issues waiting on them.
    var moreBadgeCount: Int { errorsBadgeCount + work.needsCount(feed: feed) }

    /// A missed check from the Digest, sent the same way.
    func sendToTech(_ item: ChecklistItem, date: String) async -> String? {
        let failure = await sendToTech(text: DayDigestPresentation.techMessage(for: item, date: date))
        if failure == nil { digest.markSent(item, date: date) }
        return failure
    }

    /// Several days' missed checks in one message (This week). Only misses not
    /// sent yet, unless `again` is set; each sent one is marked.
    func sendMissesToTech(dates: [String], again: Bool = false) async -> String? {
        let days = dates.compactMap { date -> (label: String, date: String, missed: [ChecklistItem])? in
            guard let day = digest.days[date] else { return nil }
            let missed = DayDigestPresentation.totalsMissed(day).filter { again || !digest.isSent($0, date: date) }
            return (label: WeekSection.title(date, today: "").replacingOccurrences(of: ",", with: ""), date: date, missed: missed)
        }
        guard days.contains(where: { !$0.missed.isEmpty }) else { return "Nothing new to send." }
        let failure = await sendToTech(text: DayDigestPresentation.techMessage(forMisses: days))
        if failure == nil {
            for day in days { for item in day.missed { digest.markSent(item, date: day.date) } }
        }
        return failure
    }

    /// The app's own Support session, attached, for the Inbox tab's commands
    /// and change requests (Support's replies show on the item).
    func supportChat() async -> Result<ChatViewModel, InboxModel.Failure> {
        guard let service else { return .failure(.init("Not connected.")) }
        guard let item = supportItem, item.available else { return .failure(.init("Support isn't on this Gateway.")) }
        let (model, isNew) = existingOrNewChatModel(for: item)
        if isNew || !model.isAttached { await model.attach(to: service) }
        return .success(model)
    }

    /// Anything else in red or orange on the Digest.
    func sendToTech(problem: String, detail: String, id: String, date: String) async -> String? {
        let failure = await sendToTech(text: DayDigestPresentation.techMessage(problem: problem, detail: detail, date: date))
        if failure == nil { digest.markSent(id: id, date: date) }
        return failure
    }

    /// What Tech is doing about a Digest line. Today's only: the same check on another day is another miss.
    func techNote(_ id: String, date: String) -> TechNote? {
        date == digest.todayDate ? reports.tech(id) : nil
    }

    /// A problem an agent reported (Errors), sent the same way.
    func sendToTech(_ post: AgentPost) async -> String? {
        let failure = await sendToTech(text: post.techMessage)
        if failure == nil { reports.markSentToTech(post) }
        return failure
    }

    /// A to-do, sent to the agent the owner picked as their message in its chat. A message that did not go leaves no failed copy
    /// there: the to-do is back on their list and the owner sends it again from it.
    func sendTodo(text: String, to agentId: String) async -> String? {
        guard let service else { return "Not connected." }
        guard let item = agents.first(where: { $0.agentId == agentId }), item.available else {
            return "\(AgentCatalog.displayName(for: agentId)) isn't available right now."
        }
        let (model, isNew) = existingOrNewChatModel(for: item)
        if isNew || !model.isAttached { await model.attach(to: service) }
        let failure = await model.send(text: text)
        if failure != nil, let failed = model.pending.last(where: { $0.text == text }) { model.discard(failed) }
        return failure
    }

    /// Main is still on what the owner said with Talk.
    var isChiefWorking: Bool {
        chatModels.values.contains { $0.item.agentId == TodoTalk.agentId && $0.isWorking }
    }

    private func sendToTech(text: String) async -> String? {
        guard let service else { return "Not connected." }
        guard let item = agents.first(where: { $0.agentId == Self.techAgentId }), item.available else {
            return "Tech isn't on this Gateway."
        }
        let (model, isNew) = existingOrNewChatModel(for: item)
        if isNew || !model.isAttached { await model.attach(to: service) }
        return await model.send(text: text)
    }

    private static let techMessageDates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE MMM d, h:mm a zzz"
        return formatter
    }()

    // MARK: Pairing

    /// Stores the one-time shared Gateway token for the first pairing connect.
    /// It goes straight to the Keychain and is deleted after a device token is
    /// issued. A stored device token is removed first: the client prefers it,
    /// so the new shared token would otherwise never be used.
    func savePairingToken(_ token: String) async throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let credentials, let endpoint else { return }
        try await credentials.deleteDeviceToken(gatewayOrigin: endpoint.origin, role: "operator")
        try await credentials.saveBootstrapSecret(.sharedToken(trimmed), gatewayOrigin: endpoint.origin)
        await refreshCredentialInfo()
        await reconnectNow()
    }

    func forgetDeviceToken() async {
        guard let credentials, let endpoint else { return }
        try? await credentials.deleteDeviceToken(gatewayOrigin: endpoint.origin, role: "operator")
        await refreshCredentialInfo()
    }

    /// Recovery path: deletes this iPhone's device key, device token and any
    /// pairing token, then reconnects as a brand-new device. The Gateway owner
    /// must approve the new device ID (and can remove the old one).
    func resetPairing() async throws {
        var failure: Error?
        await serialized {
            guard let credentials = self.credentials, let endpoint = self.endpoint else { return }
            await self.performStop()
            do {
                try await credentials.deleteDeviceToken(gatewayOrigin: endpoint.origin, role: "operator")
                try await credentials.deleteBootstrapSecret(gatewayOrigin: endpoint.origin)
                try await credentials.deleteDeviceKey()
            } catch {
                failure = error
            }
            self.deviceId = nil
            self.hasStoredDeviceToken = false
            await self.performStart()
        }
        if let failure { throw failure }
    }

    private func refreshCredentialInfo() async {
        guard let credentials, let endpoint else { return }
        // Read only: the Gateway client is the one place that creates the key,
        // so two first-run callers can never generate different identities.
        let raw = try? await credentials.loadDeviceKey()
        let token = try? await credentials.loadDeviceToken(gatewayOrigin: endpoint.origin, role: "operator")
        guard self.credentials.map({ $0 as AnyObject }) === (credentials as AnyObject) else { return }
        deviceId = raw.flatMap { try? DeviceIdentity(rawPrivateKey: $0).deviceId }
        hasStoredDeviceToken = token != nil
    }

    // MARK: Mock

    private static func mockOptions() -> MockGatewayServer.Options {
        var seed: [String: [(role: String, text: String)]] = [:]
        for entry in AgentCatalog.entries {
            seed[SessionKeys.app(agentId: entry.id)] = [
                (role: "assistant", text: "Mock mode: this is a stand-in for \(entry.displayName). Nothing here reaches the real Gateway or Slack."),
            ]
        }
        // A reply with headings, a list and a table (styling in bubbles).
        seed[SessionKeys.app(agentId: "collab")]? += [
            (role: "user", text: "Which apps should the winter campaign cover?"),
            (role: "assistant", text: """
            ### Winter campaign
            - Runs three weeks, starting in January.
            - Has a landing page, a calendar and a `cost calculator`.

            **Still open**
            I need one more detail: which app leads.

            ## How I see the apps

            | Role | App |
            |---|---|
            | For coaches | Pitch Planner |
            | For players | Touches |
            | For the town | NBTX Guide |

            > A planning idea, not a fact.

            ---
            1. Pick the app that leads.
            2. Link the pages to each other.
            """),
        ]
        // One reply written in several notes, shown as one bubble with its steps.
        seed[SessionKeys.app(agentId: "qa")]? += [
            (role: "user", text: "Why did the digest fail this morning?"),
            (role: "assistant@mock-run-1", text: "Narrowing the search to the digest job."),
            (role: "assistant@mock-run-1", text: "Checking the cron log for the 7 AM run."),
            (role: "assistant@mock-run-1", text: "Found it: the board token had expired."),
            (role: "assistant@mock-run-1", text: "The digest failed because the board token expired at 6:58 AM. I renewed it and re-ran the digest; it finished at 7:12 AM."),
        ]
        // A reply with pictures and a file, sent while it worked (pictures show in the bubble).
        seed[SessionKeys.app(agentId: "content")]? += [
            (role: "user", text: "Send me the Sample Shoot contact sheet."),
            (role: "assistant@mock-run-2+media", text: "Rendering the four frames.\nMEDIA:/Users/mock/Desktop/contact-sheet.png"),
            (role: "assistant@mock-run-2", text: "Here's the **contact sheet** (A–C) and a story frame. The shot list is attached too."),
        ]
        let agents = (AgentCatalog.entries + [AgentCatalog.support]).map {
            AgentSummary(id: $0.id, name: $0.displayName, description: $0.blurb, kind: "agent")
        }
        return MockGatewayServer.Options(agents: agents, seedTranscripts: seed, cronJobs: MockOpsData.jobs())
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? GatewayClientError {
            switch error {
            case .notConnected: return "Not connected."
            case .connectionLost: return "Connection lost."
            case .stopped: return "Stopped."
            case .timeout(let method): return "Timed out (\(method))."
            case .payloadTooLarge: return "Message too large."
            case .server(let shape): return shape.message
            case .decoding(let detail): return "Unexpected reply (\(detail))."
            }
        }
        return error.localizedDescription
    }
}
