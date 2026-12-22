import CryptoKit
import Foundation

/// In-process stand-in for the OpenClaw Gateway (protocol v4 subset).
///
/// Used by the unit tests and by the app's "Mock Gateway" mode, so the UI runs
/// the real client stack (handshake, signing, requests, streaming, reconnect)
/// without any network. It verifies the device signature with the same v3
/// payload rules the real Gateway uses and rejects unknown connect fields the
/// way the Gateway's closed schemas do.
///
/// Supported methods: `connect`, `agents.list`, `chat.history`, `chat.send`,
/// `sessions.create`, `sessions.messages.subscribe`, `sessions.messages.unsubscribe`,
/// `cron.list`, plus custom handlers registered by tests.
public actor MockGatewayServer {
    public struct Options: Sendable {
        public var agents: [AgentSummary]
        public var defaultAgentId: String
        public var mainKey: String
        public var scope: String
        public var tickIntervalMs: Int
        public var sendTicks: Bool
        /// Require device pairing approval (`approvePairing`) before hello-ok.
        public var requirePairing: Bool
        /// When set, a connect without a device token must carry this shared token.
        public var sharedToken: String?
        public var replyChunkDelay: Duration
        public var replyWordsPerChunk: Int
        public var serverVersion: String
        public var seedTranscripts: [String: [(role: String, text: String)]]
        /// Scheduled jobs for `cron.list`.
        public var cronJobs: [CronJob]
        public var replyBuilder: @Sendable (_ agentId: String, _ userText: String) -> String

        public init(
            agents: [AgentSummary] = AgentCatalog.entries.map {
                AgentSummary(id: $0.id, name: $0.displayName, description: $0.blurb, kind: "agent")
            },
            defaultAgentId: String = "main",
            mainKey: String = "main",
            scope: String = "per-sender",
            tickIntervalMs: Int = 15_000,
            sendTicks: Bool = true,
            requirePairing: Bool = false,
            sharedToken: String? = nil,
            replyChunkDelay: Duration = .milliseconds(80),
            replyWordsPerChunk: Int = 2,
            serverVersion: String = GatewayProtocol.pinnedOpenClawVersion,
            seedTranscripts: [String: [(role: String, text: String)]] = [:],
            cronJobs: [CronJob] = [],
            replyBuilder: @escaping @Sendable (_ agentId: String, _ userText: String) -> String = MockGatewayServer.defaultReply
        ) {
            self.agents = agents
            self.defaultAgentId = defaultAgentId
            self.mainKey = mainKey
            self.scope = scope
            self.tickIntervalMs = tickIntervalMs
            self.sendTicks = sendTicks
            self.requirePairing = requirePairing
            self.sharedToken = sharedToken
            self.replyChunkDelay = replyChunkDelay
            self.replyWordsPerChunk = replyWordsPerChunk
            self.serverVersion = serverVersion
            self.seedTranscripts = seedTranscripts
            self.cronJobs = cronJobs
            self.replyBuilder = replyBuilder
        }
    }

    public static let defaultReply: @Sendable (String, String) -> String = { agentId, userText in
        let name = AgentCatalog.entry(for: agentId)?.displayName ?? agentId
        return "(\(name), mock Gateway) I got your message: \u{201C}\(userText)\u{201D}. "
            + "This reply is streamed word by word so the live view can be checked without a real connection."
    }

    /// Result a custom handler returns.
    public enum MockResponse: Sendable {
        case ok(JSONValue)
        case error(GatewayErrorShape)
    }

    public struct RecordedRequest: Sendable, Equatable {
        public let connectionId: Int
        public let method: String
        public let params: JSONValue?
    }

    private struct Connection {
        let id: Int
        let socket: any GatewaySocket
        let challenge: ConnectChallenge
        var authenticated = false
        var deviceId: String?
        var caps: Set<String> = []
        var subscriptions: Set<String> = []
        var nextSeq = 1
        var tickTask: Task<Void, Never>?
    }

    private struct TranscriptRow {
        let id: String
        let seq: Int
        let role: String
        let text: String
        let timestamp: Int64
        var replyToPreview: String? = nil
        var imageCount = 0
        var runId: String? = nil
        /// Gateway-served pictures and files after the text (see `mockMediaBlocks`).
        var media: [JSONValue] = []

        var json: JSONValue {
            var content: [JSONValue] = []
            if !text.isEmpty { content.append(.object(["type": .string("text"), "text": .string(text)])) }
            for _ in 0..<imageCount { content.append(.object(["type": .string("image"), "mimeType": .string("image/jpeg")])) }
            content += media
            var object: [String: JSONValue] = [
                "role": .string(role),
                "content": .array(content),
                "timestamp": .int(timestamp),
                "__openclaw": .object(["id": .string(id), "seq": .int(Int64(seq))]
                    .merging(runId.map { ["runId": JSONValue.string($0)] } ?? [:]) { first, _ in first }),
            ]
            if let replyToPreview { object["replyToPreview"] = .object(["text": .string(replyToPreview)]) }
            return .object(object)
        }
    }

    /// An `ask_user` prompt the mock agent waits on.
    private struct MockQuestion {
        var record: AgentQuestion
        var answers: [String: [String]]?
    }

    public private(set) var options: Options
    public private(set) var connectionCount = 0
    public private(set) var recordedRequests: [RecordedRequest] = []
    public private(set) var lastConnectParams: ConnectParams?
    public private(set) var pendingPairing: [String: String] = [:] // requestId -> deviceId

    private var connections: [Int: Connection] = [:]
    private var nextConnectionId = 1
    private var refuseConnects = 0
    private var skipSeqOnce = false
    private var approvedDevices: Set<String> = []
    private var issuedTokens: [String: String] = [:] // token -> deviceId
    private var transcripts: [String: [TranscriptRow]] = [:]
    private var sessionIds: [String: String] = [:]
    private var sendAcks: [String: JSONValue] = [:] // idempotencyKey -> ack
    private var activeRuns: [String: [String: String]] = [:] // sessionKey -> runId -> text so far
    private var customHandlers: [String: @Sendable (JSONValue?) async -> MockResponse] = [:]
    private var streamTasks: [String: Task<Void, Never>] = [:] // runId -> reply stream
    private var runSessions: [String: (sessionKey: String, agentId: String)] = [:]
    private var questions: [String: MockQuestion] = [:]

    public init(options: Options = Options()) {
        self.options = options
        var seeded: [String: [TranscriptRow]] = [:]
        for (sessionKey, rows) in options.seedTranscripts {
            for row in rows {
                // "assistant@run" seeds an agent note of that run: several of them make one reply with steps.
                // A "+media" ending adds two pictures and a PDF, as the Gateway lists sent media.
                let withMedia = row.role.hasSuffix("+media")
                let role = withMedia ? String(row.role.dropLast("+media".count)) : row.role
                let parts = role.split(separator: "@", maxSplits: 1).map(String.init)
                Self.append(to: &seeded, sessionKey: sessionKey, role: parts[0], text: row.text)
                if parts.count == 2, let last = seeded[sessionKey]?.indices.last { seeded[sessionKey]?[last].runId = parts[1] }
                if withMedia, let last = seeded[sessionKey]?.indices.last {
                    seeded[sessionKey]?[last].media = Self.mockMediaBlocks(sessionKey: sessionKey)
                }
            }
        }
        self.transcripts = seeded
    }

    /// Transport that connects to this server in memory.
    public nonisolated func makeTransport() -> any GatewayTransport {
        InProcessGatewayTransport(server: self)
    }

    // MARK: Test controls

    public func approvePairing(requestId: String) {
        guard let deviceId = pendingPairing.removeValue(forKey: requestId) else { return }
        approvedDevices.insert(deviceId)
    }

    /// Simulates the network dropping every connection.
    public func dropAllConnections(code: Int = 1006, reason: String = "mock drop") async {
        for connection in connections.values {
            connection.tickTask?.cancel()
            await connection.socket.close(code: code, reason: reason)
        }
        connections.removeAll()
    }

    /// The next `count` connection attempts fail as if the host were unreachable.
    public func refuseNextConnections(_ count: Int) {
        refuseConnects = count
    }

    public func setSendTicks(_ enabled: Bool) {
        options.sendTicks = enabled
        if !enabled {
            for id in connections.keys {
                connections[id]?.tickTask?.cancel()
                connections[id]?.tickTask = nil
            }
        }
    }

    /// The next event to each connection skips one outer sequence number.
    public func skipNextEventSequenceNumber() {
        skipSeqOnce = true
    }

    public func setHandler(for method: String, _ handler: @escaping @Sendable (JSONValue?) async -> MockResponse) {
        customHandlers[method] = handler
    }

    /// Emits an event to every authenticated connection.
    public func emit(event name: String, payload: JSONValue?) async {
        for id in connections.keys where connections[id]?.authenticated == true {
            await sendEvent(to: id, name: name, payload: payload)
        }
    }

    public func authenticatedConnectionCount() -> Int {
        connections.values.filter(\.authenticated).count
    }

    public func requests(named method: String) -> [RecordedRequest] {
        recordedRequests.filter { $0.method == method }
    }

    public func transcriptTexts(sessionKey: String) -> [String] {
        (transcripts[sessionKey] ?? []).map { "\($0.role): \($0.text)" }
    }

    public func shutdown() async {
        for task in streamTasks.values { task.cancel() }
        streamTasks.removeAll()
        await dropAllConnections(code: 1001, reason: "server shutdown")
    }

    // MARK: Accepting

    func acceptClient() throws -> any GatewaySocket {
        if refuseConnects > 0 {
            refuseConnects -= 1
            throw URLError(.cannotConnectToHost)
        }
        let pair = InProcessSocketPair()
        attach(serverSocket: pair.server)
        return pair.client
    }

    /// Serves any server-side socket (used by the in-process transport and by
    /// the localhost WebSocket bridge in tests).
    public func attach(serverSocket: any GatewaySocket) {
        connectionCount += 1
        let id = nextConnectionId
        nextConnectionId += 1
        let challenge = ConnectChallenge(nonce: UUID().uuidString.lowercased(), ts: Self.nowMs())
        connections[id] = Connection(id: id, socket: serverSocket, challenge: challenge)
        Task { await self.serve(connectionId: id) }
    }

    private func serve(connectionId id: Int) async {
        guard let connection = connections[id] else { return }
        let socket = connection.socket
        let challengePayload = try? WireCoding.jsonValue(from: connection.challenge)
        await sendRaw(to: socket, frame: Self.eventFrame(name: "connect.challenge", payload: challengePayload, seq: nil))

        while true {
            let text: String
            do {
                text = try await socket.receive()
            } catch {
                break
            }
            guard connections[id] != nil else { break }
            guard let request = try? WireCoding.makeDecoder().decode(InboundRequestFrame.self, from: Data(text.utf8)), request.type == "req" else {
                await socket.close(code: 1007, reason: "invalid JSON")
                break
            }
            recordedRequests.append(RecordedRequest(connectionId: id, method: request.method, params: request.params))
            if connections[id]?.authenticated != true {
                guard request.method == "connect" else {
                    await socket.close(code: 1008, reason: "connect required")
                    break
                }
                let keepOpen = await handleConnect(connectionId: id, request: request)
                if !keepOpen {
                    await socket.close(code: 1008, reason: "connect rejected")
                    break
                }
                continue
            }
            await handle(connectionId: id, request: request)
        }
        connections[id]?.tickTask?.cancel()
        connections[id] = nil
    }

    // MARK: Handshake

    private static let connectKeys: Set<String> = [
        "minProtocol", "maxProtocol", "client", "caps", "includeSessionMessageBodies", "commands",
        "computerUse", "workerRuns", "permissions", "pathEnv", "role", "scopes", "modelCatalog",
        "device", "auth", "locale", "userAgent",
    ]
    private static let clientKeys: Set<String> = [
        "id", "displayName", "version", "buildId", "platform", "deviceFamily", "modelIdentifier",
        "timeZone", "mode", "instanceId",
    ]
    private static let authKeys: Set<String> = [
        "token", "bootstrapToken", "deviceToken", "password", "approvalRuntimeToken", "agentRuntimeIdentityToken",
    ]
    private static let deviceKeys: Set<String> = ["id", "publicKey", "signature", "signedAt", "nonce"]
    private static let knownClientIds: Set<String> = [
        "webchat-ui", "openclaw-control-ui", "openclaw-browser-copilot", "openclaw-tui", "webchat", "cli",
        "gateway-client", "openclaw-macos", "openclaw-linux", "openclaw-ios", "openclaw-watchos",
        "openclaw-android", "node-host", "openclaw-worker", "test", "fingerprint", "openclaw-probe",
    ]
    private static let knownClientModes: Set<String> = ["webchat", "cli", "ui", "backend", "node", "worker", "probe", "test"]

    /// Returns false when the socket should be closed.
    private func handleConnect(connectionId id: Int, request: InboundRequestFrame) async -> Bool {
        guard let connection = connections[id] else { return false }
        func reject(_ code: String, _ message: String, details: JSONValue? = nil) async -> Bool {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: code, message: message, details: details)))
            return false
        }

        // Closed-schema checks, like the Gateway's TypeBox validators.
        guard let raw = request.params?.objectValue else { return await reject("INVALID_REQUEST", "connect params required") }
        if let extra = Set(raw.keys).subtracting(Self.connectKeys).first {
            return await reject("INVALID_REQUEST", "unexpected connect field: \(extra)")
        }
        if let client = raw["client"]?.objectValue, let extra = Set(client.keys).subtracting(Self.clientKeys).first {
            return await reject("INVALID_REQUEST", "unexpected client field: \(extra)")
        }
        if let auth = raw["auth"]?.objectValue, let extra = Set(auth.keys).subtracting(Self.authKeys).first {
            return await reject("INVALID_REQUEST", "unexpected auth field: \(extra)")
        }
        if let device = raw["device"]?.objectValue, Set(device.keys) != Self.deviceKeys {
            return await reject("INVALID_REQUEST", "device must have exactly id, publicKey, signature, signedAt, nonce")
        }
        guard let params = try? WireCoding.decode(ConnectParams.self, from: .object(raw)) else {
            return await reject("INVALID_REQUEST", "invalid connect params")
        }
        lastConnectParams = params

        guard params.minProtocol <= GatewayProtocol.version, params.maxProtocol >= GatewayProtocol.version else {
            return await reject("INVALID_REQUEST", "protocol mismatch", details: .object(["code": .string("PROTOCOL_MISMATCH")]))
        }
        guard Self.knownClientIds.contains(params.client.id), Self.knownClientModes.contains(params.client.mode) else {
            return await reject("INVALID_REQUEST", "unknown client id or mode")
        }

        // Device proof.
        guard let device = params.device else {
            return await reject("INVALID_REQUEST", "device identity required", details: .object(["code": .string("DEVICE_IDENTITY_REQUIRED")]))
        }
        guard let rawKey = Base64URL.decode(device.publicKey), rawKey.count == 32 else {
            return await reject("INVALID_REQUEST", "device public key invalid", details: .object(["code": .string("DEVICE_AUTH_PUBLIC_KEY_INVALID")]))
        }
        guard DeviceIdentity.deviceId(forRawPublicKey: rawKey) == device.id else {
            return await reject("INVALID_REQUEST", "device identity mismatch", details: .object(["code": .string("DEVICE_AUTH_DEVICE_ID_MISMATCH")]))
        }
        guard device.nonce == connection.challenge.nonce else {
            return await reject("INVALID_REQUEST", "device nonce mismatch", details: .object(["code": .string("DEVICE_AUTH_NONCE_MISMATCH")]))
        }
        guard device.signedAt == connection.challenge.ts else {
            return await reject("INVALID_REQUEST", "device signature expired", details: .object(["code": .string("DEVICE_AUTH_SIGNATURE_EXPIRED")]))
        }
        let payload = DeviceAuthPayload.v3(DeviceAuthFields(
            deviceId: device.id,
            clientId: params.client.id,
            clientMode: params.client.mode,
            role: params.role,
            scopes: params.scopes,
            signedAtMs: device.signedAt,
            token: params.auth?.token ?? params.auth?.deviceToken ?? params.auth?.bootstrapToken,
            nonce: device.nonce,
            platform: params.client.platform,
            deviceFamily: params.client.deviceFamily
        ))
        guard DeviceIdentity.verify(signatureBase64URL: device.signature, payload: payload, publicKeyBase64URL: device.publicKey) else {
            return await reject("INVALID_REQUEST", "device signature invalid", details: .object(["code": .string("DEVICE_AUTH_SIGNATURE_INVALID")]))
        }

        // Credentials.
        var issueToken: String?
        if let deviceToken = params.auth?.deviceToken {
            guard issuedTokens[deviceToken] == device.id else {
                return await reject("INVALID_REQUEST", "device token mismatch", details: .object(["code": .string("AUTH_DEVICE_TOKEN_MISMATCH")]))
            }
            issueToken = deviceToken
        } else {
            if let shared = options.sharedToken, params.auth?.token != shared {
                return await reject("INVALID_REQUEST", "unauthorized", details: .object([
                    "code": .string("AUTH_TOKEN_MISMATCH"),
                    "canRetryWithDeviceToken": .bool(false),
                    "recommendedNextStep": .string("update_auth_credentials"),
                ]))
            }
            if options.requirePairing && !approvedDevices.contains(device.id) {
                let requestId = pendingPairing.first(where: { $0.value == device.id })?.key ?? "req-\(UUID().uuidString.prefix(8).lowercased())"
                pendingPairing[requestId] = device.id
                return await reject("NOT_PAIRED", "pairing required", details: .object([
                    "code": .string("PAIRING_REQUIRED"),
                    "requestId": .string(requestId),
                    "deviceId": .string(device.id),
                    "recommendedNextStep": .string("review_auth_configuration"),
                    "pauseReconnect": .bool(true),
                ]))
            }
            let token = "mock-device-\(UUID().uuidString.lowercased())"
            issuedTokens[token] = device.id
            issueToken = token
        }

        connections[id]?.authenticated = true
        connections[id]?.deviceId = device.id
        connections[id]?.caps = Set(params.caps)

        var auth: [String: JSONValue] = [
            "role": .string(params.role),
            "scopes": .array(params.scopes.map { .string($0) }),
        ]
        if let issueToken { auth["deviceToken"] = .string(issueToken) }
        let echoed = params.caps.filter { $0 == GatewayClientCapability.sessionScopedStreamDeltas || $0 == GatewayClientCapability.chatOnlyAssistantText }
        let hello: JSONValue = .object([
            "type": .string("hello-ok"),
            "protocol": .int(Int64(GatewayProtocol.version)),
            "server": .object(["version": .string(options.serverVersion), "connId": .string("mock-conn-\(id)")]),
            "features": .object([
                "methods": .array(["agents.list", "artifacts.download", "chat.abort", "chat.history", "chat.send", "cron.list", "question.list", "question.resolve",
                                   "sessions.create", "sessions.messages.subscribe", "sessions.messages.unsubscribe"].map { .string($0) }),
                "events": .array(["chat", "question.requested", "question.resolved", "tick"].map { .string($0) }),
                "capabilities": .array(echoed.map { .string($0) }),
            ]),
            "snapshot": .object([:]),
            "auth": .object(auth),
            "policy": .object([
                "maxPayload": .int(Int64(GatewayProtocol.defaultMaxPayloadBytes)),
                "maxBufferedBytes": .int(50 * 1024 * 1024),
                "tickIntervalMs": .int(Int64(options.tickIntervalMs)),
                "attachments": .object(["maxBytes": .int(20 * 1024 * 1024), "maxImageBytes": .int(6 * 1024 * 1024)]),
            ]),
        ])
        await respond(to: id, requestId: request.id, result: .ok(hello))
        startTicks(connectionId: id)
        return true
    }

    private func startTicks(connectionId id: Int) {
        guard options.sendTicks else { return }
        let interval = Duration.milliseconds(options.tickIntervalMs)
        connections[id]?.tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                guard await self.tickIfActive(connectionId: id) else { return }
            }
        }
    }

    private func tickIfActive(connectionId id: Int) async -> Bool {
        guard connections[id] != nil, options.sendTicks else { return false }
        await sendEvent(to: id, name: "tick", payload: .object(["ts": .int(Self.nowMs())]))
        return true
    }

    // MARK: Methods

    private func handle(connectionId id: Int, request: InboundRequestFrame) async {
        if let handler = customHandlers[request.method] {
            // Like the Gateway: starts are FIFO, completions run concurrently,
            // so slow handlers do not block later requests.
            let params = request.params
            let requestId = request.id
            Task { [weak self] in
                let result = await handler(params)
                await self?.respond(to: id, requestId: requestId, result: result)
            }
            return
        }
        switch request.method {
        case "agents.list":
            let result = AgentsListResult(defaultId: options.defaultAgentId, mainKey: options.mainKey, scope: options.scope, agents: options.agents)
            await respond(to: id, requestId: request.id, result: .ok((try? WireCoding.jsonValue(from: result)) ?? .null))

        case "chat.history":
            guard let sessionKey = request.params?["sessionKey"]?.stringValue, !sessionKey.isEmpty else {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "sessionKey required")))
                return
            }
            let limit = request.params?["limit"]?.int64Value.map(Int.init) ?? 200
            let rows = transcripts[sessionKey] ?? []
            let page = rows.suffix(limit)
            let active = activeRuns[sessionKey] ?? [:]
            var result: [String: JSONValue] = [
                "sessionKey": .string(sessionKey),
                "sessionId": .string(sessionId(for: sessionKey)),
                "messages": .array(page.map(\.json)),
                "hasMore": .bool(rows.count > page.count),
                "sessionInfo": .object([
                    "hasActiveRun": .bool(!active.isEmpty),
                    "activeRunIds": .array(active.keys.sorted().map { .string($0) }),
                ]),
            ]
            if let (runId, text) = active.min(by: { $0.key < $1.key }) {
                result["inFlightRun"] = .object(["runId": .string(runId), "text": .string(text)])
            }
            await respond(to: id, requestId: request.id, result: .ok(.object(result)))

        case "chat.send":
            await handleChatSend(connectionId: id, request: request)

        case "chat.abort":
            await handleChatAbort(connectionId: id, request: request)

        case "question.list":
            let pending = questions.values.map(\.record).filter(\.isPending).sorted { ($0.createdAtMs ?? 0) < ($1.createdAtMs ?? 0) }
            await respond(to: id, requestId: request.id, result: .ok((try? WireCoding.jsonValue(from: QuestionListResult(questions: pending))) ?? .null))

        case "question.resolve":
            await handleQuestionResolve(connectionId: id, request: request)

        case "sessions.create":
            // Subset of the real closed schema; `key` adopts an existing session.
            let params = request.params?.objectValue ?? [:]
            let unknown = Set(params.keys).subtracting(Self.sessionsCreateKeys)
            guard unknown.isEmpty else {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "unexpected property: \(unknown.sorted().joined(separator: ", "))")))
                return
            }
            guard let key = params["key"]?.stringValue, !key.isEmpty else {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "key required")))
                return
            }
            let created = transcripts[key] == nil && sessionIds[key] == nil
            let sid = sessionId(for: key)
            let agentId = params["agentId"]?.stringValue ?? SessionKeys.agentId(from: key) ?? options.defaultAgentId
            await respond(to: id, requestId: request.id, result: .ok(.object([
                "key": .string(key), "sessionId": .string(sid), "agentId": .string(agentId), "created": .bool(created),
            ])))

        case "sessions.messages.subscribe":
            guard let key = request.params?["key"]?.stringValue else {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "key required")))
                return
            }
            connections[id]?.subscriptions.insert(key)
            let agentId = request.params?["agentId"]?.stringValue ?? SessionKeys.agentId(from: key) ?? options.defaultAgentId
            await respond(to: id, requestId: request.id, result: .ok(.object(["key": .string(key), "agentId": .string(agentId)])))

        case "cron.list":
            let params = request.params?.objectValue ?? [:]
            let offset = params["offset"]?.int64Value.map(Int.init) ?? 0
            let limit = params["limit"]?.int64Value.map(Int.init) ?? 50
            let page = Array(options.cronJobs.dropFirst(offset).prefix(limit))
            let next = offset + page.count
            let result = CronListResult(jobs: page, total: options.cronJobs.count, hasMore: next < options.cronJobs.count, nextOffset: next < options.cronJobs.count ? next : nil)
            await respond(to: id, requestId: request.id, result: .ok((try? WireCoding.jsonValue(from: result)) ?? .null))

        case "artifacts.download":
            // Like the Gateway: the same route with a ticket, for media this session's transcript lists.
            let sessionKey = request.params?["sessionKey"]?.stringValue ?? ""
            let artifactId = request.params?["artifactId"]?.stringValue ?? ""
            let known = (transcripts[sessionKey] ?? []).flatMap(\.media).compactMap(ChatMedia.parse(block:))
            guard let media = known.first(where: { $0.artifactId == artifactId }) else {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "NOT_FOUND", message: "artifact not found")))
                return
            }
            await respond(to: id, requestId: request.id, result: .ok(.object([
                "artifact": .object(["id": .string(media.artifactId), "type": .string(media.isImage ? "image" : "file"),
                                     "sessionKey": .string(sessionKey)]),
                "url": .string(media.path + "?mediaTicket=mock-conn-\(id)%2Fmock-ticket"),
                "expiresAt": .string("2099-01-01T00:00:00.000Z"),
            ])))

        case "sessions.messages.unsubscribe":
            if let key = request.params?["key"]?.stringValue { connections[id]?.subscriptions.remove(key) }
            await respond(to: id, requestId: request.id, result: .ok(.object(["ok": .bool(true)])))

        default:
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "unknown method: \(request.method)")))
        }
    }

    private static let sessionsCreateKeys: Set<String> = [
        "key", "idempotencyKey", "agentId", "surface", "label", "displayName", "titleSource", "category", "model",
    ]

    private static let chatSendKeys: Set<String> = [
        "sessionKey", "agentId", "sessionId", "expectedSessionId", "message", "mentions", "appContext", "workContext",
        "intent", "useTalkSettings", "thinking", "fastMode", "fastAutoOnSeconds", "queueMode", "deliver",
        "originatingChannel", "originatingTo", "originatingAccountId", "originatingThreadId", "replyToId",
        "attachments", "toolBindings", "timeoutMs", "systemInputProvenance", "systemProvenanceReceipt",
        "suppressCommandInterpretation", "widgetPrompt", "expectedLeafEntryId", "expectedSessionRoutingContract",
        "expectedPermissionMode", "expectedToolOverrides", "idempotencyKey",
    ]

    private func handleChatSend(connectionId id: Int, request: InboundRequestFrame) async {
        guard let raw = request.params?.objectValue else {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "params required")))
            return
        }
        if let extra = Set(raw.keys).subtracting(Self.chatSendKeys).first {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "unexpected field: \(extra)")))
            return
        }
        guard
            let sessionKey = raw["sessionKey"]?.stringValue, !sessionKey.isEmpty,
            let message = raw["message"]?.stringValue,
            let idempotencyKey = raw["idempotencyKey"]?.stringValue, !idempotencyKey.isEmpty
        else {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "sessionKey, message and idempotencyKey required")))
            return
        }
        if let ack = sendAcks[idempotencyKey] {
            await respond(to: id, requestId: request.id, result: .ok(ack))
            return
        }
        let attachments = raw["attachments"]?.arrayValue ?? []
        if attachments.contains(where: { ($0["content"]?.stringValue ?? "").isEmpty }) {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "attachment content must be base64 string")))
            return
        }
        var replyToPreview: String?
        if let replyToId = raw["replyToId"]?.stringValue {
            guard let target = transcripts[sessionKey]?.first(where: { $0.id == replyToId }) else {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "reply target not found")))
                return
            }
            replyToPreview = String(target.text.prefix(240))
        }
        let agentId = raw["agentId"]?.stringValue ?? SessionKeys.agentId(from: sessionKey) ?? options.defaultAgentId
        let runId = "run-\(UUID().uuidString.prefix(12).lowercased())"
        let ack: JSONValue = .object(["runId": .string(runId), "status": .string("started")])
        sendAcks[idempotencyKey] = ack
        appendRow(sessionKey: sessionKey, role: "user", text: message, replyToPreview: replyToPreview, imageCount: attachments.count)
        activeRuns[sessionKey, default: [:]][runId] = ""
        runSessions[runId] = (sessionKey, agentId)
        await respond(to: id, requestId: request.id, result: .ok(ack))

        var reply = options.replyBuilder(agentId, message)
        if !attachments.isEmpty { reply = "Got your photo\(attachments.count == 1 ? "" : "s") (\(attachments.count)). " + reply }
        if let replyToPreview { reply = "About “\(replyToPreview.prefix(40))”: " + reply }
        let asks = message.lowercased().contains("ask me")
        let task = Task { [weak self] in
            guard let self else { return }
            await self.streamReply(runId: runId, sessionKey: sessionKey, agentId: agentId,
                                   reply: asks ? "Before I go ahead, I need one decision from you." : reply, asks: asks)
        }
        streamTasks[runId] = task
    }

    /// Stops a run: keeps the text so far and emits `aborted`.
    private func handleChatAbort(connectionId id: Int, request: InboundRequestFrame) async {
        guard let sessionKey = request.params?["sessionKey"]?.stringValue, !sessionKey.isEmpty else {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "sessionKey required")))
            return
        }
        let requested = request.params?["runId"]?.stringValue
        let runIds = requested.map { [$0] } ?? Array((activeRuns[sessionKey] ?? [:]).keys)
        var aborted: [String] = []
        for runId in runIds {
            guard let partial = activeRuns[sessionKey]?[runId] else { continue }
            streamTasks.removeValue(forKey: runId)?.cancel()
            activeRuns[sessionKey]?[runId] = nil
            for (questionId, question) in questions where question.record.runId == runId && question.record.isPending {
                questions[questionId]?.record.status = "cancelled"
                await emitToAll(name: "question.resolved", payload: .object(["id": .string(questionId), "status": .string("cancelled")]))
            }
            if !partial.isEmpty { appendRow(sessionKey: sessionKey, role: "assistant", text: partial) }
            let agentId = runSessions[runId]?.agentId ?? SessionKeys.agentId(from: sessionKey) ?? options.defaultAgentId
            await emitChat(sessionKey: sessionKey, payload: .object([
                "runId": .string(runId), "sessionKey": .string(sessionKey), "agentId": .string(agentId),
                "seq": .int(1_000_000), "state": .string("aborted"), "stopReason": .string("user"),
                "message": .object(["role": .string("assistant"), "content": .array([.object(["type": .string("text"), "text": .string(partial)])])]),
            ]), deltaOnly: false)
            aborted.append(runId)
        }
        await respond(to: id, requestId: request.id, result: .ok(.object([
            "ok": .bool(true), "aborted": .bool(!aborted.isEmpty), "runIds": .array(aborted.map { .string($0) }),
        ])))
    }

    private func handleQuestionResolve(connectionId id: Int, request: InboundRequestFrame) async {
        guard let questionId = request.params?["id"]?.stringValue, var question = questions[questionId] else {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "unknown question")))
            return
        }
        guard question.record.isPending else {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "question is no longer pending")))
            return
        }
        if request.params?["cancel"]?.boolValue == true {
            question.record.status = "cancelled"
            questions[questionId] = question
            await respond(to: id, requestId: request.id, result: .ok(.object(["status": .string("cancelled")])))
            await emitToAll(name: "question.resolved", payload: .object(["id": .string(questionId), "status": .string("cancelled")]))
            return
        }
        guard let answers = request.params?["answers"]?["answers"]?.objectValue else {
            await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "answers required")))
            return
        }
        var chosen: [String: [String]] = [:]
        for item in question.record.questions {
            let values = answers[item.id]?.arrayValue?.compactMap(\.stringValue) ?? []
            let known = Set(item.options.map(\.answerValue))
            if values.isEmpty || (item.isOther != true && values.contains { !known.contains($0) }) {
                await respond(to: id, requestId: request.id, result: .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "question '\(item.id)' contains an unknown option")))
                return
            }
            chosen[item.id] = values
        }
        question.record.status = "answered"
        question.answers = chosen
        questions[questionId] = question
        let payload: JSONValue = .object(["answers": .object(chosen.mapValues { .array($0.map { .string($0) }) })])
        await respond(to: id, requestId: request.id, result: .ok(.object(["status": .string("answered"), "answers": payload])))
        await emitToAll(name: "question.resolved", payload: .object(["id": .string(questionId), "status": .string("answered"), "answers": payload]))
    }

    private func emitToAll(name: String, payload: JSONValue) async {
        for (id, connection) in connections where connection.authenticated {
            await sendEvent(to: id, name: name, payload: payload)
        }
    }

    /// The question the mock agent asks when a message says "ask me".
    static func sampleQuestion(id: String, sessionKey: String, agentId: String, runId: String) -> AgentQuestion {
        let now = nowMs()
        return AgentQuestion(
            id: id,
            message: "I drafted a reply to the Instagram comment on today's post.",
            questions: [AgentQuestion.Item(
                id: "decision", header: "Reply", question: "Post the reply now?",
                options: [
                    .init(label: "Approve", description: "Post it as drafted", recommended: true),
                    .init(label: "Change it", description: "Tell me what to change"),
                    .init(label: "Not now"),
                ],
                isOther: true
            )],
            agentId: agentId, sessionKey: sessionKey, runId: runId,
            createdAtMs: now, expiresAtMs: now + 900_000, status: "pending"
        )
    }

    private func streamReply(runId: String, sessionKey: String, agentId: String, reply: String, asks: Bool = false) async {
        var reply = reply
        var runSeq = 0
        func chatPayload(_ fields: [String: JSONValue]) -> JSONValue {
            var base: [String: JSONValue] = [
                "runId": .string(runId),
                "sessionKey": .string(sessionKey),
                "agentId": .string(agentId),
                "seq": .int(Int64(runSeq)),
            ]
            for (key, value) in fields { base[key] = value }
            return .object(base)
        }
        func messageSnapshot(_ text: String) -> JSONValue {
            .object(["role": .string("assistant"), "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
        }

        await emitChat(sessionKey: sessionKey, payload: chatPayload(["state": .string("status"), "phase": .string("waiting_for_state")]), deltaOnly: true)
        let words = reply.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var sent = ""
        var index = 0
        var first = true
        while index < words.count {
            try? await Task.sleep(for: options.replyChunkDelay)
            if Task.isCancelled { return }
            let end = min(index + max(1, options.replyWordsPerChunk), words.count)
            var chunk = words[index..<end].joined(separator: " ")
            if index > 0 { chunk = " " + chunk }
            sent += chunk
            index = end
            activeRuns[sessionKey]?[runId] = sent
            runSeq += 2 // run-local seq may skip numbers
            var fields: [String: JSONValue] = ["state": .string("delta"), "deltaText": .string(chunk)]
            if first {
                fields["message"] = messageSnapshot(sent) // first text frame carries the snapshot
                first = false
            }
            await emitChat(sessionKey: sessionKey, payload: chatPayload(fields), deltaOnly: true)
        }
        if asks {
            // Like `ask_user`: the run waits for their answer (or a stop).
            let questionId = "q-\(UUID().uuidString.prefix(8).lowercased())"
            questions[questionId] = MockQuestion(record: Self.sampleQuestion(id: questionId, sessionKey: sessionKey, agentId: agentId, runId: runId))
            if let record = questions[questionId]?.record, let payload = try? WireCoding.jsonValue(from: record) {
                await emitToAll(name: "question.requested", payload: payload)
            }
            while questions[questionId]?.record.isPending == true {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            let answer = questions[questionId]?.answers?["decision"]?.first
            let more = answer.map { " Thanks: going with “\($0)”." } ?? " Okay, I'll leave it for now."
            sent += more
            reply += more
            activeRuns[sessionKey]?[runId] = sent
            runSeq += 2
            await emitChat(sessionKey: sessionKey, payload: chatPayload(["state": .string("delta"), "deltaText": .string(more)]), deltaOnly: true)
        }
        try? await Task.sleep(for: options.replyChunkDelay)
        if Task.isCancelled { return }
        runSeq += 1
        streamTasks[runId] = nil
        appendRow(sessionKey: sessionKey, role: "assistant", text: reply)
        activeRuns[sessionKey]?[runId] = nil
        await emitChat(sessionKey: sessionKey, payload: chatPayload([
            "state": .string("final"),
            "message": messageSnapshot(reply),
            "stopReason": .string("end_turn"),
        ]), deltaOnly: false)
    }

    /// `session-scoped-stream-deltas`: deltas only to subscribers of that
    /// session; terminal states to every authenticated connection.
    private func emitChat(sessionKey: String, payload: JSONValue, deltaOnly: Bool) async {
        for (id, connection) in connections where connection.authenticated {
            if deltaOnly && connection.caps.contains(GatewayClientCapability.sessionScopedStreamDeltas) && !connection.subscriptions.contains(sessionKey) {
                continue
            }
            await sendEvent(to: id, name: "chat", payload: payload)
        }
    }

    // MARK: Sending

    private func respond(to id: Int, requestId: String, result: MockResponse) async {
        guard let socket = connections[id]?.socket else { return }
        var frame: [String: JSONValue] = ["type": .string("res"), "id": .string(requestId)]
        switch result {
        case .ok(let payload):
            frame["ok"] = .bool(true)
            frame["payload"] = payload
        case .error(let error):
            frame["ok"] = .bool(false)
            frame["error"] = (try? WireCoding.jsonValue(from: error)) ?? .null
        }
        await sendRaw(to: socket, frame: .object(frame))
    }

    private func sendEvent(to id: Int, name: String, payload: JSONValue?) async {
        guard var connection = connections[id] else { return }
        if skipSeqOnce {
            connection.nextSeq += 1
            skipSeqOnce = false
        }
        let seq = connection.nextSeq
        connection.nextSeq += 1
        connections[id] = connection
        await sendRaw(to: connection.socket, frame: Self.eventFrame(name: name, payload: payload, seq: seq))
    }

    private func sendRaw(to socket: any GatewaySocket, frame: JSONValue) async {
        guard let data = try? WireCoding.makeEncoder().encode(frame) else { return }
        try? await socket.send(String(decoding: data, as: UTF8.self))
    }

    private static func eventFrame(name: String, payload: JSONValue?, seq: Int?) -> JSONValue {
        var frame: [String: JSONValue] = ["type": .string("event"), "event": .string(name)]
        if let payload { frame["payload"] = payload }
        if let seq { frame["seq"] = .int(Int64(seq)) }
        return .object(frame)
    }

    // MARK: Transcript

    private func sessionId(for sessionKey: String) -> String {
        if let id = sessionIds[sessionKey] { return id }
        let id = UUID().uuidString.lowercased()
        sessionIds[sessionKey] = id
        return id
    }

    private func appendRow(sessionKey: String, role: String, text: String, replyToPreview: String? = nil, imageCount: Int = 0) {
        Self.append(to: &transcripts, sessionKey: sessionKey, role: role, text: text)
        if replyToPreview != nil || imageCount > 0, var rows = transcripts[sessionKey], !rows.isEmpty {
            rows[rows.count - 1].replyToPreview = replyToPreview
            rows[rows.count - 1].imageCount = imageCount
            transcripts[sessionKey] = rows
        }
    }

    /// Two pictures (wide and tall) and a PDF, shaped like the Gateway's managed media blocks.
    static func mockMediaBlocks(sessionKey: String) -> [JSONValue] {
        let key = sessionKey.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))) ?? sessionKey
        func route(_ id: String) -> String { "/api/chat/media/outgoing/\(key)/\(id)/full" }
        let wide = "8a5c1f2e-3b4d-4e6f-9a1b-2c3d4e5f6a71", tall = "8a5c1f2e-3b4d-4e6f-9a1b-2c3d4e5f6a72"
        let pdf = "8a5c1f2e-3b4d-4e6f-9a1b-2c3d4e5f6a73"
        return [
            .object(["type": .string("image"), "artifactId": .string("artifact_managed_image_" + wide), "url": .string(route(wide)),
                     "openUrl": .string(route(wide)), "alt": .string("Contact sheet"), "mimeType": .string("image/jpeg"),
                     "width": .int(2048), "height": .int(984), "sizeBytes": .int(193_428)]),
            .object(["type": .string("image"), "artifactId": .string("artifact_managed_image_" + tall), "url": .string(route(tall)),
                     "openUrl": .string(route(tall)), "alt": .string("Story frame"), "mimeType": .string("image/png"),
                     "width": .int(1080), "height": .int(1920), "sizeBytes": .int(402_110)]),
            .object(["type": .string("attachment"), "attachment": .object([
                "artifactId": .string("artifact_managed_media_" + pdf), "url": .string(route(pdf)), "kind": .string("document"),
                "label": .string("Shot list.pdf"), "mimeType": .string("application/pdf"), "sizeBytes": .int(88_204)])]),
        ]
    }

    private static func append(to transcripts: inout [String: [TranscriptRow]], sessionKey: String, role: String, text: String) {
        var rows = transcripts[sessionKey] ?? []
        let seq = (rows.last?.seq ?? 0) + 1
        rows.append(TranscriptRow(id: UUID().uuidString.lowercased(), seq: seq, role: role, text: text, timestamp: nowMs()))
        transcripts[sessionKey] = rows
    }

    static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }
}

/// `GatewayTransport` that connects to a `MockGatewayServer` in memory.
public struct InProcessGatewayTransport: GatewayTransport {
    let server: MockGatewayServer

    public init(server: MockGatewayServer) {
        self.server = server
    }

    public func open(url: URL) async throws -> any GatewaySocket {
        try await server.acceptClient()
    }
}
