import Foundation
import XCTest
@testable import InhoBotCore

final class RequestResponseTests: XCTestCase {
    func testAgentsListRoundTripAndMainSessionKeys() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()

        let roster = try await withDeadline { try await service.loadRoster() }
        XCTAssertEqual(roster.agents.map(\.id), AgentCatalog.entries.map(\.id))
        XCTAssertEqual(roster.mainSessionKey(for: "qa"), "agent:qa:main")
        XCTAssertEqual(roster.appSessionKey(for: "qa"), "agent:qa:direct:inhobot-phone")

        let items = AgentListItem.merge(roster: roster)
        XCTAssertEqual(items.first(where: { $0.agentId == "qa" })?.displayName, "Tech")
        XCTAssertTrue(items.allSatisfy(\.available))
        // Each agent chat is the app's own direct session, not the main session.
        XCTAssertEqual(items.first?.sessionKey, "agent:main:direct:inhobot-phone")
        XCTAssertEqual(SessionKeys.app(agentId: "qa", scope: "global"), "global")

        // Only the app's chats are listed, in its order, even when the Gateway has more.
        let bigRoster = AgentsListResult(defaultId: "main", mainKey: "main", scope: "per-sender", agents:
            ["main", "sales", "qa", "content", "nbtx", "collab", "analyst", "support", "books", "digital-pr", "seo-strategist"].map { AgentSummary(id: $0) })
        XCTAssertEqual(AgentListItem.merge(roster: bigRoster).map(\.agentId),
                       ["main", "content", "qa", "collab", "sales", "nbtx", "books", "digital-pr", "seo-strategist"])

        await service.stop()
        await server.shutdown()
    }

    func testAppSessionIsCreatedOnceBeforeFirstUse() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()
        _ = try await waitForConnected(client)

        let target = ChatTarget(agentId: "qa", sessionKey: SessionKeys.app(agentId: "qa"))
        try await withDeadline { try await service.open(target) }
        _ = try await withDeadline { try await service.history(target) }
        _ = try await withDeadline { try await service.send("hi", to: target, idempotencyKey: UUID().uuidString) }

        let creates = await server.requests(named: "sessions.create")
        XCTAssertEqual(creates.count, 1, "created once, then reused")
        XCTAssertEqual(creates.first?.params?["key"]?.stringValue, "agent:qa:direct:inhobot-phone")
        XCTAssertEqual(creates.first?.params?["agentId"]?.stringValue, "qa")
        XCTAssertEqual(creates.first?.params?["displayName"]?.stringValue, GatewayChatService.appSessionDisplayName)

        await service.stop()
        await server.shutdown()
    }

    func testRefusedSessionCreateDoesNotBlockChat() async throws {
        let server = MockGatewayServer()
        await server.setHandler(for: "sessions.create") { _ in
            .error(GatewayErrorShape(code: "INVALID_REQUEST", message: "refused"))
        }
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()
        _ = try await waitForConnected(client)

        let target = ChatTarget(agentId: "qa", sessionKey: SessionKeys.app(agentId: "qa"))
        _ = try await withDeadline { try await service.history(target) }
        _ = try await withDeadline { try await service.history(target) }
        let creates = await server.requests(named: "sessions.create")
        XCTAssertEqual(creates.count, 1, "a refusal is not retried")

        await service.stop()
        await server.shutdown()
    }

    func testConcurrentRequestsAreCorrelatedById() async throws {
        let server = MockGatewayServer()
        await server.setHandler(for: "test.slow") { _ in
            try? await Task.sleep(for: .milliseconds(300))
            return .ok(.object(["which": .string("slow")]))
        }
        await server.setHandler(for: "test.fast") { params in
            .ok(.object(["which": .string("fast"), "echo": params ?? .null]))
        }
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)

        let order = Collector<String>()
        async let slow: JSONValue = {
            let value = try await client.request("test.slow")
            await order.append("slow")
            return value
        }()
        try await Task.sleep(for: .milliseconds(20))
        async let fast: JSONValue = {
            let value = try await client.request("test.fast", params: .object(["n": .int(7)]))
            await order.append("fast")
            return value
        }()

        let (slowResult, fastResult) = try await (slow, fast)
        XCTAssertEqual(slowResult["which"]?.stringValue, "slow")
        XCTAssertEqual(fastResult["which"]?.stringValue, "fast")
        XCTAssertEqual(fastResult["echo"]?["n"]?.int64Value, 7)
        let completionOrder = await order.values
        XCTAssertEqual(completionOrder, ["fast", "slow"], "responses can arrive out of order")

        await client.stop()
        await server.shutdown()
    }

    func testServerErrorIsTyped() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)

        do {
            _ = try await client.request("no.such.method")
            XCTFail("expected error")
        } catch GatewayClientError.server(let shape) {
            XCTAssertEqual(shape.code, "INVALID_REQUEST")
        }

        await client.stop()
        await server.shutdown()
    }

    func testRequestTimesOut() async throws {
        let server = MockGatewayServer()
        await server.setHandler(for: "test.hang") { _ in
            try? await Task.sleep(for: .seconds(3))
            return .ok(.null)
        }
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)

        do {
            _ = try await client.request("test.hang", timeout: .milliseconds(150))
            XCTFail("expected timeout")
        } catch let error as GatewayClientError {
            XCTAssertEqual(error, .timeout(method: "test.hang"))
        }
        await client.stop()
        await server.shutdown()
    }

    func testRequestMadeBeforeConnectWaitsForHello() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        let early = Task { try await client.request("agents.list") }
        try await Task.sleep(for: .milliseconds(50))
        await client.start()
        let result = try await withDeadline { try await early.value }
        XCTAssertEqual(result["defaultId"]?.stringValue, "main")
        await client.stop()
        await server.shutdown()
    }

    func testOversizedRequestIsRejectedLocally() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)
        let big = String(repeating: "x", count: GatewayProtocol.defaultMaxPayloadBytes + 10)
        do {
            _ = try await client.request("test.big", params: .object(["blob": .string(big)]))
            XCTFail("expected payloadTooLarge")
        } catch GatewayClientError.payloadTooLarge(let bytes, let limit) {
            XCTAssertGreaterThan(bytes, limit)
        }
        let stillConnected = await client.state.isConnected
        XCTAssertTrue(stillConnected, "connection stays usable for a smaller retry")
        await client.stop()
        await server.shutdown()
    }
}
