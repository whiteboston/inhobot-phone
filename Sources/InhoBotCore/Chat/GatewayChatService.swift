import Foundation

/// The chat a screen is bound to: an agent and its main session key.
public struct ChatTarget: Sendable, Hashable {
    public let agentId: String
    public let sessionKey: String

    public init(agentId: String, sessionKey: String) {
        self.agentId = agentId
        self.sessionKey = sessionKey
    }
}

/// High-level chat API the UI uses, on top of `GatewayClient`:
/// agent roster, history, send, live `chat` events, and per-session message
/// subscriptions that are renewed after every reconnect (clients.md,
/// "Recover state after reconnect").
public actor GatewayChatService {
    public let client: GatewayClient

    private var openTargets: [ChatTarget: String] = [:]
    /// Connection id each open target was last subscribed on (one subscribe per connection).
    private var subscribedOn: [ChatTarget: String] = [:]
    private var lastConnId: String?
    private var stateTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var chatSubscribers: [UUID: AsyncStream<ChatEvent>.Continuation] = [:]
    private var reconnectSubscribers: [UUID: AsyncStream<String>.Continuation] = [:]
    private var questionSubscribers: [UUID: AsyncStream<QuestionEvent>.Continuation] = [:]
    /// Session keys already created or adopted with `sessions.create`.
    private var ensuredSessions: Set<String> = []

    /// Title the Gateway shows for the app's chats (e.g. in the Control UI).
    public static let appSessionDisplayName = "InhoBot iPhone"
    /// The name the group chat's sessions (Main's and Collab's) show on the Mac.
    public static let groupSessionDisplayName = "InhoBot group chat"

    public init(client: GatewayClient) {
        self.client = client
    }

    public func start() async {
        guard stateTask == nil else { return }
        let events = await client.events()
        eventTask = Task { [weak self] in
            for await event in events {
                switch event.name {
                case "chat":
                    guard let chat = try? event.decodePayload(ChatEvent.self) else { continue }
                    await self?.broadcast(chat)
                case "question.requested":
                    guard let question = try? event.decodePayload(AgentQuestion.self) else { continue }
                    await self?.broadcast(.requested(question))
                case "question.resolved":
                    guard let resolved = try? event.decodePayload(QuestionResolvedEvent.self) else { continue }
                    await self?.broadcast(.resolved(resolved))
                default:
                    continue
                }
            }
        }
        let states = await client.stateUpdates()
        stateTask = Task { [weak self] in
            for await state in states {
                if case .connected(let info) = state {
                    await self?.didConnect(connId: info.connId)
                }
            }
        }
        await client.start()
    }

    public func stop() async {
        stateTask?.cancel()
        eventTask?.cancel()
        stateTask = nil
        eventTask = nil
        await client.stop()
        for continuation in chatSubscribers.values { continuation.finish() }
        for continuation in reconnectSubscribers.values { continuation.finish() }
        for continuation in questionSubscribers.values { continuation.finish() }
        chatSubscribers.removeAll()
        reconnectSubscribers.removeAll()
        questionSubscribers.removeAll()
    }

    public func reconnectNow() async {
        await client.reconnectNow()
    }

    public func connectionStates() async -> AsyncStream<GatewayConnectionState> {
        await client.stateUpdates()
    }

    /// Live `chat` events for every session the connection receives.
    public func chatEvents() -> AsyncStream<ChatEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ChatEvent>.makeStream()
        chatSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeChatSubscriber(id) }
        }
        return stream
    }

    /// Agent questions asked and resolved (`question.requested` / `question.resolved`).
    public func questionEvents() -> AsyncStream<QuestionEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<QuestionEvent>.makeStream()
        questionSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeQuestionSubscriber(id) }
        }
        return stream
    }

    /// The Gateway's photo size limit, once connected.
    public func attachmentPolicy() async -> AttachmentPolicy? {
        if case .connected(let info) = await client.state { return info.attachmentPolicy }
        return nil
    }

    /// Yields the new connection id after every successful (re)connect, after
    /// open sessions were re-subscribed. Screens reload history on it.
    public func reconnects() -> AsyncStream<String> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream()
        reconnectSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeReconnectSubscriber(id) }
        }
        return stream
    }

    // MARK: RPCs

    private struct EmptyParams: Codable, Sendable {}

    public func loadRoster() async throws -> AgentsListResult {
        try await client.call("agents.list", params: EmptyParams(), as: AgentsListResult.self)
    }

    public func history(_ target: ChatTarget, limit: Int = 100) async throws -> ChatHistoryPage {
        try await ensureSession(target)
        return try await client.call(
            "chat.history",
            params: ChatHistoryParams(sessionKey: target.sessionKey, agentId: target.agentId, limit: limit),
            as: ChatHistoryPage.self
        )
    }

    /// The newest messages of a chat, for unread counts, without creating its session first (a chat the owner never opened
    /// stays unopened on the Gateway). nil when there is no such session yet or the call fails: no count then.
    public func peekHistory(_ target: ChatTarget, limit: Int = 30) async -> ChatHistoryPage? {
        try? await client.call(
            "chat.history",
            params: ChatHistoryParams(sessionKey: target.sessionKey, agentId: target.agentId, limit: limit),
            as: ChatHistoryPage.self
        )
    }

    /// Where to fetch a picture or file an agent sent, best first: the route with a fresh `artifacts.download`
    /// ticket (5 minutes), then the plain route (some Gateways accept the Tailscale identity alone). Both on the
    /// Gateway's own origin. Throws when the Gateway no longer has it.
    public func mediaURLs(for media: ChatMedia) async throws -> [URL] {
        let gateway = client.configuration.endpoint.url
        let result = try await client.request("artifacts.download", params: .object([
            "sessionKey": .string(media.sessionKey),
            "artifactId": .string(media.artifactId),
        ]))
        guard let path = result["url"]?.stringValue, let route = ChatMedia.route(path),
              route.attachmentId == media.attachmentId, route.sessionKey == media.sessionKey,
              result["artifact"]?["id"]?.stringValue ?? media.artifactId == media.artifactId,
              let ticketed = ChatMedia.httpURL(path: path, gateway: gateway) else {
            throw ChatMediaError.unavailable
        }
        return [ticketed] + [ChatMedia.httpURL(path: media.path, gateway: gateway)].compactMap { $0 }
    }

    /// Sends one message. Keep `idempotencyKey` with the pending message and
    /// reuse it verbatim on retry; the Gateway then never runs it twice.
    public func send(_ text: String, to target: ChatTarget, idempotencyKey: String, sessionId: String? = nil,
                     replyToId: String? = nil, attachments: [ChatAttachment] = []) async throws -> ChatSendAck {
        try await ensureSession(target)
        return try await client.call(
            "chat.send",
            params: ChatSendParams(
                sessionKey: target.sessionKey,
                agentId: target.agentId,
                message: text,
                idempotencyKey: idempotencyKey,
                sessionId: sessionId,
                replyToId: replyToId,
                attachments: attachments.isEmpty ? nil : attachments
            ),
            as: ChatSendAck.self,
            timeout: attachments.isEmpty ? nil : .seconds(90)
        )
    }

    /// Stops a run (`chat.abort`). Without a run id the Gateway stops the
    /// session's current run.
    public func abort(_ target: ChatTarget, runId: String?) async throws {
        _ = try await client.request(
            "chat.abort",
            params: try WireCoding.jsonValue(from: ChatAbortParams(sessionKey: target.sessionKey, agentId: target.agentId, runId: runId))
        )
    }

    /// Questions waiting on an answer that this device may answer.
    public func pendingQuestions() async throws -> [AgentQuestion] {
        try await client.call("question.list", params: EmptyParams(), as: QuestionListResult.self).questions.filter(\.isPending)
    }

    public func answer(questionId: String, answers: [String: [String]]) async throws {
        _ = try await client.request(
            "question.resolve",
            params: try WireCoding.jsonValue(from: QuestionAnswerParams(id: questionId, answers: answers, resolvedBy: Self.appSessionDisplayName))
        )
    }

    public func skip(questionId: String) async throws {
        _ = try await client.request(
            "question.resolve",
            params: try WireCoding.jsonValue(from: QuestionCancelParams(id: questionId, resolvedBy: Self.appSessionDisplayName))
        )
    }

    /// Every scheduled job, without payloads (`cron.list`, read scope).
    public func cronJobs(maxPages: Int = 5) async throws -> [CronJob] {
        var jobs: [CronJob] = []
        var offset: Int?
        for _ in 0..<maxPages {
            let page = try await client.call("cron.list", params: CronListParams(offset: offset), as: CronListResult.self)
            jobs.append(contentsOf: page.jobs)
            guard page.hasMore == true, let next = page.nextOffset, next > (offset ?? 0) else { break }
            offset = next
        }
        return jobs
    }

    /// Subscribes to a session's live messages and keeps it subscribed across
    /// reconnects. When not connected yet, the subscribe happens on connect.
    public func open(_ target: ChatTarget) async throws {
        let subscriptionId = openTargets[target] ?? UUID().uuidString.lowercased()
        openTargets[target] = subscriptionId
        guard case .connected(let info) = await client.state, subscribedOn[target] != info.connId else { return }
        subscribedOn[target] = info.connId
        do {
            try await subscribe(target, subscriptionId: subscriptionId)
        } catch {
            subscribedOn[target] = nil
            throw error
        }
    }

    public func close(_ target: ChatTarget) async {
        subscribedOn[target] = nil
        guard let subscriptionId = openTargets.removeValue(forKey: target) else { return }
        guard await client.state.isConnected else { return }
        _ = try? await client.request(
            "sessions.messages.unsubscribe",
            params: try? WireCoding.jsonValue(from: SessionMessagesUnsubscribeParams(
                key: target.sessionKey,
                agentId: target.agentId,
                subscriptionId: subscriptionId
            )),
            timeout: .seconds(5)
        )
    }

    // MARK: Internals

    /// Creates the target's session on the Gateway, or adopts it if it exists,
    /// once per service lifetime. A server refusal (older Gateway, unexpected
    /// schema) is not retried: `chat.send` still creates the session on first
    /// use. Connection errors propagate and are retried on the next call.
    private func ensureSession(_ target: ChatTarget) async throws {
        guard target.sessionKey != "global", !ensuredSessions.contains(target.sessionKey) else { return }
        do {
            _ = try await client.request(
                "sessions.create",
                params: try WireCoding.jsonValue(from: SessionsCreateParams(
                    key: target.sessionKey,
                    agentId: target.agentId,
                    displayName: target.sessionKey.hasSuffix(GroupChat.peer) ? Self.groupSessionDisplayName
                        : Self.appSessionDisplayName
                ))
            )
        } catch GatewayClientError.server {
            // Fall through: marked as done so the refusal is not repeated.
        }
        ensuredSessions.insert(target.sessionKey)
    }

    private func subscribe(_ target: ChatTarget, subscriptionId: String) async throws {
        try await ensureSession(target)
        _ = try await client.request(
            "sessions.messages.subscribe",
            params: try WireCoding.jsonValue(from: SessionMessagesSubscribeParams(
                key: target.sessionKey,
                agentId: target.agentId,
                subscriptionId: subscriptionId
            ))
        )
    }

    private func didConnect(connId: String) async {
        guard connId != lastConnId else { return }
        let isReconnect = lastConnId != nil
        lastConnId = connId
        for (target, subscriptionId) in openTargets {
            // Re-check each time: `close`/`open` can run during the awaits below.
            guard openTargets[target] == subscriptionId, subscribedOn[target] != connId else { continue }
            subscribedOn[target] = connId
            do {
                try await subscribe(target, subscriptionId: subscriptionId)
            } catch {
                if subscribedOn[target] == connId { subscribedOn[target] = nil }
                continue
            }
            if openTargets[target] != subscriptionId {
                // Closed while subscribing: release the observer we just created.
                if subscribedOn[target] == connId { subscribedOn[target] = nil }
                _ = try? await client.request(
                    "sessions.messages.unsubscribe",
                    params: try? WireCoding.jsonValue(from: SessionMessagesUnsubscribeParams(
                        key: target.sessionKey, agentId: target.agentId, subscriptionId: subscriptionId
                    )),
                    timeout: .seconds(5)
                )
            }
        }
        if isReconnect {
            for continuation in reconnectSubscribers.values { continuation.yield(connId) }
        }
    }

    private func broadcast(_ event: ChatEvent) {
        for continuation in chatSubscribers.values { continuation.yield(event) }
    }

    private func broadcast(_ event: QuestionEvent) {
        for continuation in questionSubscribers.values { continuation.yield(event) }
    }

    private func removeQuestionSubscriber(_ id: UUID) { questionSubscribers[id] = nil }

    private func removeChatSubscriber(_ id: UUID) { chatSubscribers[id] = nil }
    private func removeReconnectSubscriber(_ id: UUID) { reconnectSubscribers[id] = nil }
}

/// Why a picture or file could not be fetched.
public enum ChatMediaError: Error, Sendable, Equatable {
    /// The Gateway no longer has it, or answered with something else.
    case unavailable
}
