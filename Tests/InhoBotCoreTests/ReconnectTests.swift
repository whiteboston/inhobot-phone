import Foundation
import XCTest
@testable import InhoBotCore

final class ReconnectTests: XCTestCase {
    func testBackoffDoublesAndCaps() {
        let policy = ReconnectPolicy(jitter: 0)
        let delays = (1...7).map { policy.delay(forAttempt: $0, random: 0.5) }
        XCTAssertEqual(delays, [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30)])

        let jittered = ReconnectPolicy(jitter: 0.2)
        XCTAssertEqual(jittered.delay(forAttempt: 1, random: 0), .milliseconds(800))
        XCTAssertEqual(jittered.delay(forAttempt: 1, random: 1), .milliseconds(1200))
        XCTAssertEqual(jittered.delay(forAttempt: 10, random: 1), .seconds(30), "jitter never exceeds the cap")
    }

    func testReconnectsAfterDropAndRenewsSessionSubscription() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        let reconnects = await service.reconnects()
        await service.start()
        let target = ChatTarget(agentId: "content", sessionKey: "agent:content:main")
        try await withDeadline { try await service.open(target) }
        _ = try await waitForConnected(client)
        try await waitUntil("first subscribe") {
            await server.requests(named: "sessions.messages.subscribe").contains { $0.connectionId == 1 }
        }

        let states = Collector<GatewayConnectionState>()
        let stateStream = await client.stateUpdates()
        let stateTask = Task { for await state in stateStream { await states.append(state) } }

        await server.dropAllConnections()
        let newConnId = try await withDeadline { () -> String? in
            for await connId in reconnects { return connId }
            return nil
        }
        XCTAssertEqual(newConnId, "mock-conn-2")

        try await waitUntil("re-subscribe on new connection") {
            await server.requests(named: "sessions.messages.subscribe").contains { $0.connectionId == 2 }
        }
        let subscribes = await server.requests(named: "sessions.messages.subscribe")
        XCTAssertEqual(subscribes.compactMap { $0.params?["key"]?.stringValue }.filter { $0 == target.sessionKey }.count, 2)
        let subscriptionIds = Set(subscribes.compactMap { $0.params?["subscriptionId"]?.stringValue })
        XCTAssertEqual(subscriptionIds.count, 1, "same observer id across reconnects")

        let observed = await states.values
        XCTAssertTrue(observed.contains { if case .waitingToReconnect = $0 { return true } else { return false } })

        // The renewed connection works.
        let roster = try await withDeadline { try await service.loadRoster() }
        XCTAssertEqual(roster.defaultId, "main")

        stateTask.cancel()
        await service.stop()
        await server.shutdown()
    }

    func testPendingRequestFailsWhenConnectionDrops() async throws {
        let server = MockGatewayServer()
        await server.setHandler(for: "test.slow") { _ in
            try? await Task.sleep(for: .seconds(2))
            return .ok(.null)
        }
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)

        let pending = Task { try await client.request("test.slow") }
        try await Task.sleep(for: .milliseconds(50))
        await server.dropAllConnections()
        do {
            _ = try await withDeadline { try await pending.value }
            XCTFail("expected connectionLost")
        } catch let error as GatewayClientError {
            XCTAssertEqual(error, .connectionLost, "pending requests are failed, never replayed")
        }
        await client.stop()
        await server.shutdown()
    }

    func testKeepsRetryingWhileGatewayUnreachable() async throws {
        let server = MockGatewayServer()
        await server.refuseNextConnections(3)
        let client = makeClient(server: server)
        let states = Collector<GatewayConnectionState>()
        let stream = await client.stateUpdates()
        let stateTask = Task { for await state in stream { await states.append(state) } }
        await client.start()

        _ = try await waitForConnected(client)
        let attempts = await states.values.compactMap { state -> Int? in
            if case .waitingToReconnect(let attempt, _, _) = state { return attempt }
            return nil
        }
        XCTAssertEqual(attempts, [1, 2, 3])
        stateTask.cancel()
        await client.stop()
        await server.shutdown()
    }

    func testSilentConnectionIsClosedByTickWatchdog() async throws {
        let server = MockGatewayServer(options: .init(tickIntervalMs: 100, sendTicks: false))
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)

        // No ticks and no traffic: after 2 x tickInterval the client retires
        // the socket and reconnects.
        try await waitUntil("watchdog reconnect", timeout: .seconds(3)) {
            await server.connectionCount >= 2
        }
        await client.stop()
        await server.shutdown()
    }

    func testTicksKeepConnectionAlive() async throws {
        let server = MockGatewayServer(options: .init(tickIntervalMs: 100, sendTicks: true))
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)
        try await Task.sleep(for: .milliseconds(600))
        let count = await server.connectionCount
        XCTAssertEqual(count, 1)
        let connected = await client.state.isConnected
        XCTAssertTrue(connected)
        await client.stop()
        await server.shutdown()
    }

    func testStopEndsLoopAndRejectsRequests() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)
        await client.stop()
        let state = await client.state
        XCTAssertEqual(state, .stopped)
        do {
            _ = try await client.request("agents.list")
            XCTFail("expected stopped")
        } catch let error as GatewayClientError {
            XCTAssertEqual(error, .stopped)
        }
        try await Task.sleep(for: .milliseconds(200))
        let count = await server.connectionCount
        XCTAssertEqual(count, 1, "no reconnect after stop")
        await server.shutdown()
    }
}
