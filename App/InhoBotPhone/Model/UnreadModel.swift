import Foundation
import InhoBotCore
import Observation
import UserNotifications

/// Unread counts. Agent chats: replies newer than the last one the owner saw, re-checked when the app connects, when any
/// reply finishes and once a minute while the app is open, with a read-only `chat.history` peek that never creates a
/// session. Inbox: messages the owner has not opened yet show "New". Kept on the phone only.
@MainActor
@Observable
final class UnreadModel {
    private(set) var newReplies: [String: Int] = [:]
    private(set) var state: ChatReadState
    /// Session key -> the newest message in that chat, theirs or an agent's (the Chats list's line, time and order).
    /// Kept on the phone so the list shows the moment the tab opens.
    private(set) var previews: [String: ChatPreview]
    /// The chat on screen: its replies count as read as they arrive.
    private(set) var openSessionKey: String?
    /// Inbox message ids the owner has opened. nil until the first Inbox load, which counts everything already there as seen.
    private(set) var seenInbox: Set<String>?
    /// Whether iOS lets the app show a number on its icon (Settings > Notifications).
    private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var lastFullRefresh: ContinuousClock.Instant?

    static let stateKey = "chatReadState.v1"
    static let inboxKey = "inboxSeen.v1"
    static let previewKey = "chatPreview.v1"
    static let pollInterval: Duration = .seconds(60)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        state = (defaults.data(forKey: Self.stateKey)).flatMap { try? JSONDecoder().decode(ChatReadState.self, from: $0) }
            ?? ChatReadState()
        seenInbox = (defaults.array(forKey: Self.inboxKey) as? [String]).map(Set.init)
        previews = (defaults.data(forKey: Self.previewKey))
            .flatMap { try? JSONDecoder().decode([String: ChatPreview].self, from: $0) } ?? [:]
        defaults.removeObject(forKey: "chatLastMessage.v1")     // times only; the previews replaced it
    }

    // MARK: Chats

    func badge(for sessionKey: String?) -> ChatUnreadBadge? {
        guard let sessionKey, sessionKey != openSessionKey else { return nil }
        return state.badge(sessionKey, newReplies: newReplies[sessionKey] ?? 0)
    }

    /// Chats tab and app icon: new replies (a chat marked unread counts once).
    func chatsTotal(in sessionKeys: Set<String>) -> Int {
        sessionKeys.reduce(0) { $0 + (badge(for: $1)?.weight ?? 0) }
    }

    func start(app: AppModel, service: GatewayChatService) async {
        stop()
        let events = await service.chatEvents()
        eventsTask = Task { [weak self, weak app] in
            for await event in events where event.state.isTerminal {
                guard let self, let app, event.sessionKey != self.openSessionKey else { continue }
                await self.refresh(app: app, only: event.sessionKey)
            }
        }
        pollTask = Task { [weak self, weak app] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled, let self, let app else { return }
                await self.refresh(app: app)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        eventsTask?.cancel()
        pollTask = nil
        eventsTask = nil
    }

    /// Re-counts each chat's new replies (or just `only`'s). `ifOlderThan`: skip when the last full count is newer
    /// (opening the Chats tab; the minute poll and finished replies keep the counts fresh anyway).
    ///
    /// The chats are peeked all at once, the messages are worked out off the
    /// main thread, and the counts change in one step, so the list redraws once instead of once per chat.
    func refresh(app: AppModel, only: String? = nil, ifOlderThan: Duration? = nil) async {
        guard let service = app.service else { return }
        if only == nil {
            if let ifOlderThan, let last = lastFullRefresh, ContinuousClock.now - last < ifOlderThan { return }
            guard !refreshing else { return }
            refreshing = true
        }
        defer { if only == nil { refreshing = false } }
        let targets = app.chatItems.filter(\.available).compactMap { item -> ChatTarget? in
            guard let key = item.sessionKey, only == nil || only == key else { return nil }
            return ChatTarget(agentId: item.agentId, sessionKey: key)
        }
        let pages = await withTaskGroup(of: (String, [ChatMessage]?).self) { group in
            for target in targets {
                group.addTask {
                    guard let page = await service.peekHistory(target) else { return (target.sessionKey, nil) }
                    return (target.sessionKey, page.displayMessages)
                }
            }
            var found: [String: [ChatMessage]] = [:]
            for await (key, messages) in group { if let messages { found[key] = messages } }
            return found
        }
        guard app.service === service, !pages.isEmpty else { return }
        var counts = newReplies
        var read = state
        var latest = previews
        for (key, messages) in pages {
            if let preview = ChatPreview.latest(in: messages) { latest[key] = preview }
            if key == openSessionKey {
                read.markRead(key, upTo: ChatReadState.latestReply(in: messages))
                counts[key] = 0
            } else {
                counts[key] = read.newReplies(in: messages, sessionKey: key)
            }
        }
        if only == nil { lastFullRefresh = .now }
        if counts != newReplies { newReplies = counts }
        if latest != previews {
            previews = latest
            savePreviews()
        }
        if read != state {
            state = read
            save()
        }
    }

    /// The chat is on screen with these messages: all of it is read.
    func didRead(_ sessionKey: String?, messages: [ChatMessage]) {
        guard let sessionKey else { return }
        openSessionKey = sessionKey
        state.markRead(sessionKey, upTo: ChatReadState.latestReply(in: messages))
        newReplies[sessionKey] = 0
        save()
        noteLastMessage(sessionKey, messages: messages)
    }

    func didClose(_ sessionKey: String?, messages: [ChatMessage]) {
        guard let sessionKey else { return }
        state.markRead(sessionKey, upTo: ChatReadState.latestReply(in: messages))
        newReplies[sessionKey] = 0
        if openSessionKey == sessionKey { openSessionKey = nil }
        save()
        noteLastMessage(sessionKey, messages: messages)
    }

    func preview(for sessionKey: String?) -> ChatPreview? {
        sessionKey.flatMap { previews[$0] }
    }

    /// What the owner just saw or sent in an open chat, so the list's time is right when the owner goes back.
    private func noteLastMessage(_ sessionKey: String, messages: [ChatMessage]) {
        guard let preview = ChatPreview.latest(in: messages), preview != previews[sessionKey] else { return }
        previews[sessionKey] = preview
        savePreviews()
    }

    func markUnread(_ sessionKey: String?) {
        guard let sessionKey else { return }
        state.markUnread(sessionKey)
        save()
    }

    func markRead(_ sessionKey: String?) {
        guard let sessionKey else { return }
        state.markRead(sessionKey, upTo: Date())
        newReplies[sessionKey] = 0
        save()
    }

    // MARK: Inbox

    /// The Inbox list changed. The first load ever counts everything already waiting as seen; later, ids that left
    /// the list are forgotten so the set stays small.
    func inboxChanged(ids: [String], loaded: Bool) {
        guard loaded else { return }
        if let seen = seenInbox {
            seenInbox = seen.intersection(ids)
        } else {
            seenInbox = Set(ids)
        }
        saveInbox()
    }

    func isNew(_ entryId: String) -> Bool {
        guard let seenInbox else { return false }
        return !seenInbox.contains(entryId)
    }

    func newInboxCount(in ids: [String]) -> Int {
        ids.filter(isNew).count
    }

    func markSeen(_ entryId: String) {
        guard seenInbox?.contains(entryId) == false else { return }
        seenInbox?.insert(entryId)
        saveInbox()
    }

    func markUnseen(_ entryId: String) {
        if seenInbox == nil { seenInbox = [] }
        seenInbox?.remove(entryId)
        saveInbox()
    }

    // MARK: App icon

    func refreshNotificationStatus() async {
        notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Asks iOS once (the system prompt is theirs to answer). Returns whether it is allowed.
    func requestNotifications() async -> Bool {
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.badge, .alert, .sound])) ?? false
        await refreshNotificationStatus()
        return allowed
    }

    /// The number on the app icon: new chat replies plus new emails, when the owner allowed it.
    func updateAppIcon(count: Int) async {
        if notificationStatus == .notDetermined { await refreshNotificationStatus() }
        guard notificationStatus == .authorized || notificationStatus == .provisional else { return }
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }

    // MARK: Saving

    private func save() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.stateKey) }
    }

    private func savePreviews() {
        if let data = try? JSONEncoder().encode(previews) { defaults.set(data, forKey: Self.previewKey) }
    }

    private func saveInbox() {
        defaults.set(seenInbox.map { Array($0).sorted() }, forKey: Self.inboxKey)
    }
}
