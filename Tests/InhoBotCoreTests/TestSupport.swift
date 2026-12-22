import Foundation
import XCTest
@testable import InhoBotCore

/// Endpoint for in-process tests. `.invalid` is a reserved TLD; the in-process
/// transport never resolves it, so nothing leaves the process.
let mockEndpoint = try! GatewayEndpoint(string: "wss://gateway.mock.invalid")

/// Random per-test secret: no literal tokens in the repo, even in tests.
func randomSecret() -> String { "test-secret-\(UUID().uuidString.lowercased())" }

struct TestTimeout: Error, CustomStringConvertible {
    let what: String
    var description: String { "timed out waiting for \(what)" }
}

func fastConfiguration(
    endpoint: GatewayEndpoint = mockEndpoint,
    requestTimeout: Duration = .seconds(3),
    connectTimeout: Duration = .seconds(3)
) -> GatewayClientConfiguration {
    var configuration = GatewayClientConfiguration.iPhoneApp(endpoint: endpoint, appVersion: "0.1.0-test", instanceId: "test-instance")
    configuration.requestTimeout = requestTimeout
    configuration.connectTimeout = connectTimeout
    configuration.reconnectPolicy = ReconnectPolicy(initialDelay: .milliseconds(40), maxDelay: .milliseconds(200), multiplier: 2, jitter: 0)
    configuration.locale = "en-US"
    return configuration
}

func makeClient(
    server: MockGatewayServer,
    store: any CredentialStore = InMemoryCredentialStore(),
    configuration: GatewayClientConfiguration = fastConfiguration()
) -> GatewayClient {
    GatewayClient(configuration: configuration, transport: server.makeTransport(), credentials: store, random: { 0.5 })
}

/// Polls `condition` until true or the timeout elapses.
func waitUntil(
    _ what: String,
    timeout: Duration = .seconds(5),
    _ condition: @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(15))
    }
    if await condition() { return }
    throw TestTimeout(what: what)
}

func waitForConnected(_ client: GatewayClient, timeout: Duration = .seconds(5)) async throws -> GatewayConnectionInfo {
    try await waitUntil("connected", timeout: timeout) { await client.state.isConnected }
    guard case .connected(let info) = await client.state else { throw TestTimeout(what: "connected info") }
    return info
}

/// Runs `operation` with a hard deadline so a hung test fails instead of hanging `swift test`.
func withDeadline<T: Sendable>(
    _ timeout: Duration = .seconds(10),
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw TestTimeout(what: "deadline")
        }
        let result = try await group.next()!
        group.cancelAll()
        return result
    }
}

/// Thread-safe box for collecting values from async streams in tests.
actor Collector<Value: Sendable> {
    private(set) var values: [Value] = []
    func append(_ value: Value) { values.append(value) }
    var count: Int { values.count }
}
