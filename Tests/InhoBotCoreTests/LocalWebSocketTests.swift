import Foundation
import Network
import XCTest
@testable import InhoBotCore

/// Exercises the production `URLSessionGatewayTransport` over a real WebSocket
/// on 127.0.0.1 (Network.framework listener bridged to `MockGatewayServer`).
/// Loopback only; nothing else is contacted.
final class LocalWebSocketTests: XCTestCase {
    func testURLSessionTransportHandshakeStreamingAndReconnect() async throws {
        let server = MockGatewayServer(options: .init(replyChunkDelay: .milliseconds(5)))
        let bridge = try await LoopbackWebSocketBridge.start(server: server)
        defer { bridge.stop() }

        let endpoint = try GatewayEndpoint(string: "ws://127.0.0.1:\(bridge.port)")
        let client = GatewayClient(
            configuration: fastConfiguration(endpoint: endpoint),
            transport: URLSessionGatewayTransport(),
            credentials: InMemoryCredentialStore(),
            random: { 0.5 }
        )
        let service = GatewayChatService(client: client)
        let events = await service.chatEvents()
        await service.start()

        let info = try await waitForConnected(client, timeout: .seconds(10))
        XCTAssertEqual(info.protocolVersion, 4)

        let roster = try await withDeadline { try await service.loadRoster() }
        XCTAssertEqual(roster.agents.count, AgentCatalog.entries.count)

        let target = ChatTarget(agentId: "main", sessionKey: "agent:main:main")
        try await withDeadline { try await service.open(target) }
        try await waitUntil("subscribed") { await !server.requests(named: "sessions.messages.subscribe").isEmpty }
        let ack = try await withDeadline { try await service.send("over a real socket", to: target, idempotencyKey: UUID().uuidString) }
        let finalText = try await withDeadline { () -> String in
            var assembler = ChatRunAssembler()
            for await event in events where event.runId == ack.runId {
                if let run = assembler.apply(event), run.isTerminal { return run.text }
            }
            return ""
        }
        XCTAssertEqual(finalText, MockGatewayServer.defaultReply("main", "over a real socket"))

        // Server-side close: URLSession surfaces it and the client reconnects.
        await server.dropAllConnections(code: 1001, reason: "going away")
        try await waitUntil("reconnect over socket", timeout: .seconds(10)) {
            let count = await server.connectionCount
            let state = await client.state
            return count >= 2 && state.isConnected
        }
        let again = try await withDeadline { try await service.loadRoster() }
        XCTAssertEqual(again.defaultId, "main")

        await service.stop()
        await server.shutdown()
    }
}

// MARK: - Loopback WebSocket server

final class LoopbackWebSocketBridge: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback-ws")
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(server: MockGatewayServer) async throws -> LoopbackWebSocketBridge {
        let parameters = NWParameters.tcp
        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "loopback-ws-listener")
        listener.newConnectionHandler = { connection in
            let socket = NWServerSocket(connection: connection)
            socket.start()
            Task { await server.attach(serverSocket: socket) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = ResumeOnce()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if resumed.claim() { continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        return LoopbackWebSocketBridge(listener: listener, port: port)
    }

    func stop() {
        listener.cancel()
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Server side of one accepted WebSocket connection.
final class NWServerSocket: GatewaySocket, @unchecked Sendable {
    private let connection: NWConnection
    private let inbox = FrameMailbox()
    private let queue = DispatchQueue(label: "loopback-ws-connection")

    init(connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        connection.stateUpdateHandler = { [inbox] state in
            switch state {
            case .failed, .cancelled:
                Task { await inbox.close(GatewaySocketClosed(code: 1006, reason: "connection ended")) }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveNext()
    }

    private func receiveNext() {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            if error != nil {
                Task { await self.inbox.close(GatewaySocketClosed(code: 1006, reason: "receive error")) }
                return
            }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            switch metadata?.opcode {
            case .text?:
                if let content {
                    let text = String(decoding: content, as: UTF8.self)
                    Task { await self.inbox.push(text) }
                }
                self.receiveNext()
            case .close?:
                Task { await self.inbox.close(GatewaySocketClosed(code: 1000, reason: "peer closed")) }
            default:
                self.receiveNext()
            }
        }
    }

    func send(_ text: String) async throws {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive() async throws -> String {
        try await inbox.next()
    }

    func close(code: Int, reason: String) async {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
        metadata.closeCode = .protocolCode(.goingAway)
        let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
        connection.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
        await inbox.close(GatewaySocketClosed(code: code, reason: reason))
    }
}
