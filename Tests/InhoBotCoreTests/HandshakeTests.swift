import Foundation
import XCTest
@testable import InhoBotCore

final class HandshakeTests: XCTestCase {
    func testHandshakeSendsSignedOperatorConnectAndPersistsDeviceToken() async throws {
        let server = MockGatewayServer()
        let store = InMemoryCredentialStore()
        let client = makeClient(server: server, store: store)
        await client.start()

        let info = try await waitForConnected(client)
        XCTAssertEqual(info.connId, "mock-conn-1")
        XCTAssertEqual(info.protocolVersion, 4)
        XCTAssertEqual(info.role, "operator")
        XCTAssertEqual(info.scopes, ["operator.read", "operator.write"])
        XCTAssertTrue(info.capabilities.contains(GatewayClientCapability.sessionScopedStreamDeltas))

        // What went over the wire (the mock already verified the signature,
        // device id, nonce and signedAt; a bad proof would not connect).
        let lastParams = await server.lastConnectParams
        let params = try XCTUnwrap(lastParams)
        XCTAssertEqual(params.minProtocol, 4)
        XCTAssertEqual(params.maxProtocol, 4)
        XCTAssertEqual(params.role, "operator")
        XCTAssertEqual(params.scopes, OperatorScope.phase1)
        XCTAssertFalse(params.scopes.contains(OperatorScope.admin))
        XCTAssertEqual(params.client.id, "openclaw-ios")
        XCTAssertEqual(params.client.mode, "ui")
        XCTAssertEqual(params.client.platform, "ios")
        XCTAssertEqual(Set(params.caps), Set(GatewayClientCapability.phase1))
        XCTAssertNil(params.auth, "no credentials on a fresh install without a bootstrap secret")
        let device = try XCTUnwrap(params.device)
        let identity = try await store.loadOrCreateDeviceIdentity()
        XCTAssertEqual(device.id, identity.deviceId)

        // hello-ok.auth.deviceToken is stored for this origin + role.
        let stored = await store.loadDeviceToken(gatewayOrigin: mockEndpoint.origin, role: "operator")
        XCTAssertNotNil(stored)
        XCTAssertEqual(stored?.scopes, ["operator.read", "operator.write"])

        await client.stop()
        await server.shutdown()
    }

    func testReconnectUsesStoredDeviceTokenInDeviceTokenField() async throws {
        let server = MockGatewayServer()
        let store = InMemoryCredentialStore()
        let client = makeClient(server: server, store: store)
        await client.start()
        _ = try await waitForConnected(client)
        let stored = await store.loadDeviceToken(gatewayOrigin: mockEndpoint.origin, role: "operator")

        await server.dropAllConnections()
        try await waitUntil("second connect") {
            let count = await server.connectionCount
            let state = await client.state
            return count >= 2 && state.isConnected
        }

        let lastParams = await server.lastConnectParams
        let params = try XCTUnwrap(lastParams)
        XCTAssertEqual(params.auth?.deviceToken, stored?.token)
        XCTAssertNil(params.auth?.token, "shared token is never sent once a device token exists")
        let afterReconnect = await store.loadDeviceToken(gatewayOrigin: mockEndpoint.origin, role: "operator")
        XCTAssertEqual(afterReconnect, stored, "same token re-issued: keep the stored record")

        await client.stop()
        await server.shutdown()
    }

    func testPairingRequiredPausesUntilApprovedThenDiscardsBootstrapSecret() async throws {
        let shared = randomSecret()
        let server = MockGatewayServer(options: .init(requirePairing: true, sharedToken: shared))
        let store = InMemoryCredentialStore()
        await store.saveBootstrapSecret(.sharedToken(shared), gatewayOrigin: mockEndpoint.origin)
        let client = makeClient(server: server, store: store)
        await client.start()

        try await waitUntil("pairing required") {
            if case .pairingRequired = await client.state { return true }
            return false
        }
        guard case .pairingRequired(let request) = await client.state else { return XCTFail("expected pairing state") }
        let requestId = try XCTUnwrap(request.requestId)
        XCTAssertFalse(request.autoRetrying)
        let identity = try await store.loadOrCreateDeviceIdentity()
        XCTAssertEqual(request.deviceId, identity.deviceId, "UI shows this id so the owner can match it before approving")

        // The first connect signed the shared token into the payload.
        let lastFirst = await server.lastConnectParams
        let firstParams = try XCTUnwrap(lastFirst)
        XCTAssertEqual(firstParams.auth?.token, shared)

        // Paused: no automatic retries.
        let attempts = await server.connectionCount
        try await Task.sleep(for: .milliseconds(300))
        let attemptsAfterWait = await server.connectionCount
        XCTAssertEqual(attemptsAfterWait, attempts)

        await server.approvePairing(requestId: requestId)
        await client.reconnectNow()
        _ = try await waitForConnected(client)

        let token = await store.loadDeviceToken(gatewayOrigin: mockEndpoint.origin, role: "operator")
        XCTAssertNotNil(token)
        let secret = await store.loadBootstrapSecret(gatewayOrigin: mockEndpoint.origin)
        XCTAssertNil(secret, "bootstrap secret is deleted once a device token exists")

        await client.stop()
        await server.shutdown()
    }

    func testWrongSharedTokenNeedsAttentionAndStopsRetrying() async throws {
        let server = MockGatewayServer(options: .init(sharedToken: randomSecret()))
        let store = InMemoryCredentialStore()
        await store.saveBootstrapSecret(.sharedToken(randomSecret()), gatewayOrigin: mockEndpoint.origin)
        let client = makeClient(server: server, store: store)
        await client.start()

        try await waitUntil("needs attention") {
            if case .needsAttention = await client.state { return true }
            return false
        }
        let pausedState = await client.state
        guard case .needsAttention(.authRejected(let code, _)) = pausedState else {
            return XCTFail("expected authRejected, got \(pausedState)")
        }
        XCTAssertEqual(code, "AUTH_TOKEN_MISMATCH")

        // Requests fail fast while paused instead of hanging.
        do {
            _ = try await client.request("agents.list")
            XCTFail("expected notConnected")
        } catch let error as GatewayClientError {
            XCTAssertEqual(error, .notConnected)
        }

        await client.stop()
        await server.shutdown()
    }

    func testInvalidChallengeTimestampIsRejected() async throws {
        // A scripted server that sends a challenge without a valid ts.
        let pair = InProcessSocketPair()
        struct OneShotTransport: GatewayTransport {
            let socket: InProcessSocket
            func open(url: URL) async throws -> any GatewaySocket { socket }
        }
        var configuration = fastConfiguration()
        configuration.reconnectPolicy = ReconnectPolicy(initialDelay: .seconds(60), maxDelay: .seconds(60), jitter: 0)
        let client = GatewayClient(configuration: configuration, transport: OneShotTransport(socket: pair.client), credentials: InMemoryCredentialStore())
        await client.start()
        try await pair.server.send(#"{"type":"event","event":"connect.challenge","payload":{"nonce":"n","ts":-5}}"#)

        try await waitUntil("waiting to reconnect") {
            if case .waitingToReconnect(_, _, let message) = await client.state { return message == "invalid connect.challenge" }
            return false
        }
        await client.stop()
    }
}
