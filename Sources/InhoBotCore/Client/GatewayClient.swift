import Foundation

/// Gateway WebSocket client (operator role, protocol v4).
///
/// Lifecycle per connection (docs/gateway/protocol/handshake.md, clients.md):
/// 1. open socket, wait for `connect.challenge` (`{nonce, ts}`)
/// 2. send `connect` with a device proof signed over the v3 payload
/// 3. on `hello-ok`: persist a new device token, mark connected, start the
///    tick watchdog, dispatch responses/events until the socket closes
/// 4. fail pending requests (never replayed), back off, reconnect.
///
/// Requests made while disconnected wait for the next connection until their
/// own deadline. Events are fanned out to every `events()` subscriber.
public actor GatewayClient {
    public nonisolated let configuration: GatewayClientConfiguration

    private let transport: any GatewayTransport
    private let credentials: any CredentialStore
    private let random: @Sendable () -> Double
    private let log: (@Sendable (String) -> Void)?

    public private(set) var state: GatewayConnectionState = .idle
    public private(set) var hello: HelloOk?

    private var runTask: Task<Void, Never>?
    private var stopped = false
    /// A client is one-shot: once stopped it never starts again (create a new one).
    private var hasStopped = false

    // Current connection
    private var socket: (any GatewaySocket)?
    private var generation = 0
    private var outgoing: AsyncStream<OutgoingFrame>.Continuation?
    private var writerTask: Task<Void, Never>?
    private var tickWatchdog: Task<Void, Never>?
    private var lastInbound = ContinuousClock.now
    private var lastEventSeq: Int?

    private var pending: [String: PendingRequest] = [:]
    private var connectionWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var eventSubscribers: [UUID: AsyncStream<GatewayEvent>.Continuation] = [:]
    private var stateSubscribers: [UUID: AsyncStream<GatewayConnectionState>.Continuation] = [:]

    // Wakeable sleep between attempts
    private var sleepContinuation: CheckedContinuation<Void, Never>?
    private var sleepTimer: Task<Void, Never>?
    private var sleepToken: UUID?
    private var wakeRequested = false

    private struct PendingRequest {
        let method: String
        let generation: Int
        let continuation: CheckedContinuation<JSONValue, Error>
        let timeoutTask: Task<Void, Never>
    }

    private struct OutgoingFrame: Sendable {
        let text: String
        let requestId: String?
    }

    private enum ConnectOutcome {
        case disconnected(wasConnected: Bool, message: String?)
        case retryAfter(Duration, state: GatewayConnectionState?, message: String?)
        case pause(GatewayConnectionState)
        case reconnectImmediately
    }

    public init(
        configuration: GatewayClientConfiguration,
        transport: any GatewayTransport,
        credentials: any CredentialStore,
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.transport = transport
        self.credentials = credentials
        self.random = random
        self.log = log
    }

    // MARK: - Public API

    /// Starts the connect/reconnect loop. Idempotent; does nothing after `stop()`.
    public func start() {
        guard runTask == nil, !hasStopped else { return }
        stopped = false
        runTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// Stops reconnecting, closes the socket and fails everything pending.
    public func stop() async {
        stopped = true
        hasStopped = true
        let task = runTask
        runTask = nil
        task?.cancel()
        wake()
        if let socket { await socket.close(code: 1000, reason: "client stop") }
        failPending(error: .stopped)
        failConnectionWaiters(.stopped)
        await task?.value
        setState(.stopped)
    }

    /// Skips the current backoff delay or resumes after a pause (for example
    /// after approving pairing on the Mac).
    public func reconnectNow() {
        wakeRequested = true
        wake()
    }

    /// Closes the current connection; the loop reconnects with backoff.
    public func dropConnection() async {
        if let socket { await socket.close(code: 1000, reason: "client reconnect") }
    }

    /// Event stream; each call gets its own subscriber.
    public func events() -> AsyncStream<GatewayEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<GatewayEvent>.makeStream()
        eventSubscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeEventSubscriber(id) }
        }
        return stream
    }

    /// Connection state stream, starting with the current state.
    public func stateUpdates() -> AsyncStream<GatewayConnectionState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<GatewayConnectionState>.makeStream(bufferingPolicy: .bufferingNewest(16))
        stateSubscribers[id] = continuation
        continuation.yield(state)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeStateSubscriber(id) }
        }
        return stream
    }

    /// Sends one RPC and waits for its response payload.
    public func request(_ method: String, params: JSONValue? = nil, timeout: Duration? = nil) async throws -> JSONValue {
        let deadline = ContinuousClock.now + (timeout ?? configuration.requestTimeout)
        try await awaitConnection(until: deadline, method: method)
        guard let outgoing else { throw GatewayClientError.notConnected }

        let id = UUID().uuidString.lowercased()
        let text = try Self.encode(RequestFrame(id: id, method: method, params: params))
        let limit = hello?.policy.maxPayload ?? GatewayProtocol.defaultMaxPayloadBytes
        let size = text.utf8.count
        if size > limit { throw GatewayClientError.payloadTooLarge(bytes: size, limit: limit) }
        let gen = generation

        return try await withCheckedThrowingContinuation { continuation in
            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled else { return }
                await self?.resolve(id: id, with: .failure(GatewayClientError.timeout(method: method)))
            }
            pending[id] = PendingRequest(method: method, generation: gen, continuation: continuation, timeoutTask: timeoutTask)
            outgoing.yield(OutgoingFrame(text: text, requestId: id))
        }
    }

    /// Typed convenience wrapper around `request`.
    public func call<Params: Encodable & Sendable, Result: Decodable & Sendable>(
        _ method: String,
        params: Params,
        as resultType: Result.Type,
        timeout: Duration? = nil
    ) async throws -> Result {
        let encoded = try WireCoding.jsonValue(from: params)
        let payload = try await request(method, params: encoded, timeout: timeout)
        do {
            return try WireCoding.decode(Result.self, from: payload)
        } catch {
            throw GatewayClientError.decoding("\(method): \(error)")
        }
    }

    // MARK: - Connection loop

    private func runLoop() async {
        var attempt = 0
        while !stopped && !Task.isCancelled {
            setState(.connecting(attempt: attempt))
            let outcome = await connectOnce()
            if stopped || Task.isCancelled { break }
            switch outcome {
            case .disconnected(let wasConnected, let message):
                if wasConnected { attempt = 0 }
                attempt += 1
                let delay = configuration.reconnectPolicy.delay(forAttempt: attempt, random: random())
                setState(.waitingToReconnect(attempt: attempt, delay: delay, lastError: message))
                await sleep(for: delay)
            case .retryAfter(let delay, let waitingState, let message):
                attempt += 1
                setState(waitingState ?? .waitingToReconnect(attempt: attempt, delay: delay, lastError: message))
                await sleep(for: delay)
            case .pause(let pausedState):
                setState(pausedState)
                failConnectionWaiters(.notConnected)
                await sleep(for: nil)
                attempt = 0
            case .reconnectImmediately:
                attempt = 0
            }
        }
    }

    private func connectOnce() async -> ConnectOutcome {
        let endpoint = configuration.endpoint
        let identity: DeviceIdentity
        let storedToken: StoredDeviceToken?
        let bootstrap: BootstrapSecret?
        do {
            identity = try await credentials.loadOrCreateDeviceIdentity()
            storedToken = try await credentials.loadDeviceToken(gatewayOrigin: endpoint.origin, role: configuration.role)
            bootstrap = storedToken == nil ? try await credentials.loadBootstrapSecret(gatewayOrigin: endpoint.origin) : nil
        } catch {
            return .pause(.needsAttention(.credentialStore(message: String(describing: error))))
        }

        let socket: any GatewaySocket
        do {
            socket = try await transport.open(url: endpoint.url)
        } catch {
            return .disconnected(wasConnected: false, message: "unreachable: \(error.localizedDescription)")
        }
        if stopped {
            await socket.close(code: 1000, reason: "client stop")
            return .disconnected(wasConnected: false, message: nil)
        }

        generation += 1
        let gen = generation
        self.socket = socket
        lastEventSeq = nil
        lastInbound = .now

        // Total connect deadline (not an idle timeout).
        let connectTimeout = configuration.connectTimeout
        let deadlineTask = Task { [weak self] in
            try? await Task.sleep(for: connectTimeout)
            guard !Task.isCancelled else { return }
            await self?.closeIfCurrent(generation: gen, code: 1000, reason: "connect timeout")
        }
        defer { deadlineTask.cancel() }

        // 1. Challenge
        let challenge: ConnectChallenge
        switch await awaitChallenge(socket: socket) {
        case .success(let value):
            challenge = value
        case .failure(let message):
            await socket.close(code: 1002, reason: "handshake failed")
            self.socket = nil
            return .disconnected(wasConnected: false, message: message)
        }

        // 2. Connect request
        let auth = Self.makeAuth(storedToken: storedToken, bootstrap: bootstrap)
        let client = configuration.client
        let connectId = UUID().uuidString.lowercased()
        let connectText: String
        do {
            let fields = DeviceAuthFields(
                deviceId: identity.deviceId,
                clientId: client.id,
                clientMode: client.mode,
                role: configuration.role,
                scopes: configuration.scopes,
                signedAtMs: challenge.ts,
                token: auth?.signatureToken,
                nonce: challenge.nonce,
                platform: client.platform,
                deviceFamily: client.deviceFamily
            )
            let params = ConnectParams(
                client: client,
                role: configuration.role,
                scopes: configuration.scopes,
                caps: configuration.caps,
                auth: auth,
                locale: configuration.locale,
                userAgent: configuration.userAgent,
                device: try identity.proof(for: fields)
            )
            connectText = try Self.encode(RequestFrame(id: connectId, method: "connect", params: try WireCoding.jsonValue(from: params)))
        } catch {
            await socket.close(code: 1000, reason: "client error")
            self.socket = nil
            return .pause(.needsAttention(.handshake(message: "could not build connect: \(error)")))
        }
        guard connectText.utf8.count <= GatewayProtocol.maxPreauthPayloadBytes else {
            await socket.close(code: 1000, reason: "client error")
            self.socket = nil
            return .pause(.needsAttention(.handshake(message: "connect frame exceeds pre-auth limit")))
        }
        do {
            try await socket.send(connectText)
        } catch {
            self.socket = nil
            return .disconnected(wasConnected: false, message: "send failed during handshake")
        }

        // 3. hello-ok or error
        let response: ResponseFrame
        switch await awaitResponse(id: connectId, socket: socket) {
        case .success(let value):
            response = value
        case .failure(let message):
            await socket.close(code: 1002, reason: "handshake failed")
            self.socket = nil
            return .disconnected(wasConnected: false, message: message)
        }

        guard response.ok else {
            // The connect deadline covers the handshake only; a pairing wait
            // (`waitForResolution`) may legitimately stay open much longer.
            deadlineTask.cancel()
            let error = response.error ?? GatewayErrorShape(code: "UNKNOWN", message: "connect rejected")
            let outcome = await handleConnectError(error, socket: socket, deviceId: identity.deviceId, generation: gen)
            await socket.close(code: 1000, reason: "connect rejected")
            self.socket = nil
            return outcome
        }

        let hello: HelloOk
        do {
            guard let payload = response.payload else { throw GatewayClientError.decoding("hello-ok missing payload") }
            hello = try WireCoding.decode(HelloOk.self, from: payload)
        } catch {
            await socket.close(code: 1002, reason: "bad hello")
            self.socket = nil
            return .pause(.needsAttention(.handshake(message: "unreadable hello-ok: \(error)")))
        }
        guard hello.protocol == GatewayProtocol.version else {
            await socket.close(code: 1002, reason: "protocol mismatch")
            self.socket = nil
            return .pause(.needsAttention(.protocolMismatch(message: "Gateway speaks protocol \(hello.protocol), app expects \(GatewayProtocol.version)")))
        }
        deadlineTask.cancel()

        await persistDeviceToken(hello: hello, stored: storedToken, usedBootstrap: bootstrap != nil)

        // 4. Connected
        self.hello = hello
        startWriter(socket: socket, generation: gen)
        startTickWatchdog(generation: gen, intervalMs: hello.policy.tickIntervalMs)
        setState(.connected(GatewayConnectionInfo(
            connId: hello.server.connId,
            serverVersion: hello.server.version,
            protocolVersion: hello.protocol,
            role: hello.auth.role,
            scopes: hello.auth.scopes,
            capabilities: hello.features.capabilities ?? [],
            attachmentPolicy: hello.policy.attachments
        )))
        resumeConnectionWaiters()

        let message = await receiveLoop(socket: socket, generation: gen)

        // 5. Teardown for this connection
        tickWatchdog?.cancel()
        tickWatchdog = nil
        outgoing?.finish()
        outgoing = nil
        writerTask?.cancel()
        writerTask = nil
        if self.socket != nil, gen == generation { self.socket = nil }
        self.hello = nil
        failPending(generation: gen, error: .connectionLost)
        await socket.close(code: 1000, reason: "client retire")
        return .disconnected(wasConnected: true, message: message)
    }

    private enum HandshakeStep<T> {
        case success(T)
        case failure(String)
    }

    private func awaitChallenge(socket: any GatewaySocket) async -> HandshakeStep<ConnectChallenge> {
        while true {
            let text: String
            do {
                text = try await socket.receive()
            } catch {
                return .failure("closed before challenge: \(Self.describe(error))")
            }
            lastInbound = .now
            guard case .event(let event)? = try? InboundFrame.decode(text) else { continue }
            guard event.event == "connect.challenge" else { continue }
            guard
                let payload = event.payload,
                let challenge = try? WireCoding.decode(ConnectChallenge.self, from: payload),
                challenge.ts >= 0,
                !challenge.nonce.isEmpty
            else {
                return .failure("invalid connect.challenge")
            }
            return .success(challenge)
        }
    }

    private func awaitResponse(id: String, socket: any GatewaySocket) async -> HandshakeStep<ResponseFrame> {
        while true {
            let text: String
            do {
                text = try await socket.receive()
            } catch {
                return .failure("closed during connect: \(Self.describe(error))")
            }
            lastInbound = .now
            if case .response(let response)? = try? InboundFrame.decode(text), response.id == id {
                return .success(response)
            }
        }
    }

    /// Maps a rejected `connect` to the next loop step (docs/gateway/protocol/auth.md).
    private func handleConnectError(_ error: GatewayErrorShape, socket: any GatewaySocket, deviceId: String, generation gen: Int) async -> ConnectOutcome {
        let detail = error.detailCode
        let details = error.details
        log?("connect rejected: \(error.code)/\(detail ?? "-")")

        switch detail {
        case "PAIRING_REQUIRED":
            let request = PairingRequest(
                requestId: details?["requestId"]?.stringValue,
                deviceId: details?["deviceId"]?.stringValue ?? deviceId,
                autoRetrying: true
            )
            if details?["waitForResolution"]?.boolValue == true {
                setState(.pairingRequired(request))
                // Liveness while waiting: two missed ticks when the Gateway sends
                // `tickIntervalMs`; without it, silence alone is not a disconnect.
                if let tickMs = details?["tickIntervalMs"]?.int64Value, tickMs > 0 {
                    startTickWatchdog(generation: gen, intervalMs: Int(tickMs))
                }
                let outcome = await awaitPairingResolution(socket: socket, request: request)
                tickWatchdog?.cancel()
                tickWatchdog = nil
                return outcome
            }
            if error.recommendedNextStep == "wait_then_retry" && details?["pauseReconnect"]?.boolValue != true {
                let delay = configuration.reconnectPolicy.delay(forAttempt: 3, random: random())
                return .retryAfter(delay, state: .pairingRequired(request), message: error.message)
            }
            return .pause(.pairingRequired(PairingRequest(requestId: request.requestId, deviceId: request.deviceId, autoRetrying: false)))
        case "PAIRING_REJECTED", "PAIRING_EXPIRED":
            return .pause(.needsAttention(.pairingRejected(decision: detail ?? "rejected")))
        case "AUTH_SCOPE_MISMATCH":
            return .pause(.needsAttention(.scopeMismatch(message: error.message)))
        case "OPERATOR_ACCESS_DENIED":
            // Not a credential problem: keep retrying so granted access applies.
            return .disconnected(wasConnected: false, message: error.message)
        case "AUTH_RATE_LIMITED":
            let delay = error.retryAfterMs.map { Duration.milliseconds($0) } ?? configuration.reconnectPolicy.maxDelay
            return .retryAfter(delay, state: nil, message: error.message)
        case "PROTOCOL_MISMATCH":
            return .pause(.needsAttention(.protocolMismatch(message: error.message)))
        case let code? where code.hasPrefix("DEVICE_AUTH_") || code.hasSuffix("DEVICE_IDENTITY_REQUIRED"):
            return .pause(.needsAttention(.deviceAuth(code: code, message: error.message)))
        case let code? where code.hasPrefix("AUTH_"):
            return .pause(.needsAttention(.authRejected(code: code, message: error.message)))
        default:
            break
        }

        if error.code == "UNAVAILABLE" || error.retryable == true {
            let delay = error.retryAfterMs.map { Duration.milliseconds($0) }
                ?? configuration.reconnectPolicy.delay(forAttempt: 1, random: random())
            return .retryAfter(delay, state: nil, message: error.message)
        }
        if error.code == "NOT_PAIRED" || error.code == "FORBIDDEN" {
            return .pause(.needsAttention(.authRejected(code: detail ?? error.code, message: error.message)))
        }
        return .disconnected(wasConnected: false, message: error.message)
    }

    /// Socket kept open after `PAIRING_REQUIRED` with `waitForResolution: true`:
    /// the Gateway sends `device.pair.resolved` for this request, then closes.
    private func awaitPairingResolution(socket: any GatewaySocket, request: PairingRequest) async -> ConnectOutcome {
        while !stopped {
            let text: String
            do {
                text = try await socket.receive()
            } catch {
                // Superseded request or server close: try a fresh connect.
                return .retryAfter(configuration.reconnectPolicy.initialDelay, state: .pairingRequired(request), message: "pairing wait closed")
            }
            lastInbound = .now
            guard case .event(let event)? = try? InboundFrame.decode(text), event.event == "device.pair.resolved" else { continue }
            guard let resolved = try? GatewayEvent(name: event.event, payload: event.payload, seq: event.seq).decodePayload(DevicePairResolved.self) else { continue }
            if let requestId = request.requestId, let resolvedId = resolved.requestId, requestId != resolvedId { continue }
            switch resolved.decision {
            case "approved":
                return .reconnectImmediately
            default:
                return .pause(.needsAttention(.pairingRejected(decision: resolved.decision)))
            }
        }
        return .disconnected(wasConnected: false, message: nil)
    }

    /// Returns a human-readable reason when the connection ends.
    private func receiveLoop(socket: any GatewaySocket, generation gen: Int) async -> String? {
        while true {
            let text: String
            do {
                text = try await socket.receive()
            } catch {
                return Self.describe(error)
            }
            guard gen == generation else { return "superseded" }
            lastInbound = .now
            let frame: InboundFrame
            do {
                frame = try InboundFrame.decode(text)
            } catch {
                log?("dropping undecodable frame (\(text.utf8.count) bytes)")
                continue
            }
            switch frame {
            case .response(let response):
                handleResponse(response)
            case .event(let event):
                if handleEvent(event) {
                    await socket.close(code: 1000, reason: "event sequence gap")
                    return "event sequence gap"
                }
            case .unknown:
                continue
            }
        }
    }

    private func handleResponse(_ response: ResponseFrame) {
        if response.ok {
            resolve(id: response.id, with: .success(response.payload ?? .null))
        } else {
            let error = response.error ?? GatewayErrorShape(code: "UNKNOWN", message: "request failed")
            resolve(id: response.id, with: .failure(GatewayClientError.server(error)))
        }
    }

    /// Returns true when the connection must be retired (outer `seq` gap).
    private func handleEvent(_ frame: EventFrame) -> Bool {
        let event = GatewayEvent(name: frame.event, payload: frame.payload, seq: frame.seq)
        if let seq = frame.seq {
            if let last = lastEventSeq {
                if seq <= last { return false } // duplicate or stale
                if seq > last + 1 {
                    // Lost part of the baseline. A terminal chat outcome is still
                    // authoritative, so deliver it before retiring the connection.
                    if frame.event == "chat",
                       let state = frame.payload?["state"]?.stringValue,
                       ["final", "aborted", "error"].contains(state) {
                        broadcast(event)
                    }
                    log?("event seq gap: \(last) -> \(seq)")
                    return true
                }
            }
            lastEventSeq = seq
        }
        broadcast(event)
        return false
    }

    // MARK: - Helpers

    private static func makeAuth(storedToken: StoredDeviceToken?, bootstrap: BootstrapSecret?) -> ConnectAuth? {
        if let storedToken {
            return ConnectAuth(deviceToken: storedToken.token)
        }
        switch bootstrap {
        case .sharedToken(let token)?: return ConnectAuth(token: token)
        case .password(let password)?: return ConnectAuth(password: password)
        case nil: return nil // e.g. Tailscale Serve identity auth
        }
    }

    private func persistDeviceToken(hello: HelloOk, stored: StoredDeviceToken?, usedBootstrap: Bool) async {
        guard let token = hello.auth.deviceToken, !token.isEmpty else { return }
        // Same token: keep the stored record (and its approved scopes).
        if let stored, stored.token == token { return }
        let record = StoredDeviceToken(
            gatewayOrigin: configuration.endpoint.origin,
            role: hello.auth.role,
            token: token,
            scopes: hello.auth.scopes
        )
        do {
            try await credentials.saveDeviceToken(record)
            if usedBootstrap && configuration.discardBootstrapSecretAfterPairing {
                try await credentials.deleteBootstrapSecret(gatewayOrigin: configuration.endpoint.origin)
            }
        } catch {
            log?("could not persist device token: \(type(of: error))")
        }
    }

    private func startWriter(socket: any GatewaySocket, generation gen: Int) {
        let (stream, continuation) = AsyncStream<OutgoingFrame>.makeStream()
        outgoing = continuation
        writerTask = Task { [weak self] in
            for await frame in stream {
                do {
                    try await socket.send(frame.text)
                } catch {
                    if let id = frame.requestId {
                        await self?.resolve(id: id, with: .failure(GatewayClientError.connectionLost))
                    }
                    await self?.closeIfCurrent(generation: gen, code: 1000, reason: "send failed")
                    return
                }
            }
        }
    }

    private func startTickWatchdog(generation gen: Int, intervalMs: Int) {
        tickWatchdog?.cancel()
        let interval = Duration.milliseconds(max(intervalMs, 50))
        tickWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval / 2)
                guard !Task.isCancelled, let self else { return }
                if await self.tickExpired(generation: gen, limit: interval * 2) { return }
            }
        }
    }

    private func tickExpired(generation gen: Int, limit: Duration) async -> Bool {
        guard gen == generation, let socket else { return true }
        if ContinuousClock.now - lastInbound > limit {
            log?("tick timeout, closing connection")
            await socket.close(code: GatewayProtocol.tickTimeoutCloseCode, reason: "tick timeout")
            return true
        }
        return false
    }

    private func closeIfCurrent(generation gen: Int, code: Int, reason: String) async {
        guard gen == generation, let socket else { return }
        await socket.close(code: code, reason: reason)
    }

    private func resolve(id: String, with result: Result<JSONValue, Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.timeoutTask.cancel()
        request.continuation.resume(with: result)
    }

    private func failPending(generation gen: Int? = nil, error: GatewayClientError) {
        for (id, request) in pending where gen == nil || request.generation == gen {
            pending[id] = nil
            request.timeoutTask.cancel()
            request.continuation.resume(throwing: error)
        }
    }

    private func awaitConnection(until deadline: ContinuousClock.Instant, method: String) async throws {
        if stopped { throw GatewayClientError.stopped }
        if state.isConnected, outgoing != nil { return }
        if state.isPaused { throw GatewayClientError.notConnected }
        let waiterId = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectionWaiters[waiterId] = continuation
            Task { [weak self] in
                try? await Task.sleep(until: deadline, clock: .continuous)
                await self?.failConnectionWaiter(waiterId, error: .timeout(method: method))
            }
        }
    }

    private func failConnectionWaiter(_ id: UUID, error: GatewayClientError) {
        connectionWaiters.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func resumeConnectionWaiters() {
        let waiters = connectionWaiters
        connectionWaiters.removeAll()
        for waiter in waiters.values { waiter.resume() }
    }

    private func failConnectionWaiters(_ error: GatewayClientError) {
        let waiters = connectionWaiters
        connectionWaiters.removeAll()
        for waiter in waiters.values { waiter.resume(throwing: error) }
    }

    private func broadcast(_ event: GatewayEvent) {
        for subscriber in eventSubscribers.values { subscriber.yield(event) }
    }

    private func setState(_ newState: GatewayConnectionState) {
        guard newState != state else { return }
        state = newState
        for subscriber in stateSubscribers.values { subscriber.yield(newState) }
    }

    private func removeEventSubscriber(_ id: UUID) { eventSubscribers[id] = nil }
    private func removeStateSubscriber(_ id: UUID) { stateSubscribers[id] = nil }

    /// Sleeps for `duration` (nil = until woken). `reconnectNow()`/`stop()` wake it.
    private func sleep(for duration: Duration?) async {
        if wakeRequested || stopped {
            wakeRequested = false
            return
        }
        let token = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sleepContinuation = continuation
            sleepToken = token
            if let duration {
                sleepTimer = Task { [weak self] in
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled else { return }
                    await self?.wake(token: token)
                }
            }
        }
        wakeRequested = false
    }

    private func wake(token: UUID? = nil) {
        if let token, token != sleepToken { return }
        sleepTimer?.cancel()
        sleepTimer = nil
        sleepToken = nil
        let continuation = sleepContinuation
        sleepContinuation = nil
        continuation?.resume()
    }

    private static func encode(_ frame: RequestFrame) throws -> String {
        let data = try WireCoding.makeEncoder().encode(frame)
        return String(decoding: data, as: UTF8.self)
    }

    private static func describe(_ error: Error) -> String {
        if let closed = error as? GatewaySocketClosed { return "closed (\(closed.code)) \(closed.reason)" }
        return error.localizedDescription
    }
}
