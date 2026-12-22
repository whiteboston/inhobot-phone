import Foundation

/// A device token the Gateway issued in `hello-ok.auth.deviceToken`, stored
/// together with the role and the scopes it was issued for. Tokens never cross
/// Gateway origins.
public struct StoredDeviceToken: Codable, Sendable, Equatable {
    public var gatewayOrigin: String
    public var role: String
    public var token: String
    public var scopes: [String]
    public var issuedAt: Date

    public init(gatewayOrigin: String, role: String, token: String, scopes: [String], issuedAt: Date = Date()) {
        self.gatewayOrigin = gatewayOrigin
        self.role = role
        self.token = token
        self.scopes = scopes
        self.issuedAt = issuedAt
    }
}

/// One-time bootstrap credential used only for the very first pairing connect:
/// the Gateway's shared token or password. It is discarded once a device token
/// has been issued (see `GatewayClientConfiguration.discardBootstrapSecretAfterPairing`).
/// With Tailscale Serve identity auth no bootstrap secret is needed at all.
public enum BootstrapSecret: Codable, Sendable, Equatable {
    case sharedToken(String)
    case password(String)
}

/// Where the app keeps its secrets. The app injects a Keychain-backed store
/// (`KeychainCredentialStore`); tests and mock mode use `InMemoryCredentialStore`.
/// No literal tokens anywhere in code.
public protocol CredentialStore: Sendable {
    /// Raw 32-byte Ed25519 private key, or nil if this install has no identity yet.
    func loadDeviceKey() async throws -> Data?
    func saveDeviceKey(_ rawPrivateKey: Data) async throws
    func deleteDeviceKey() async throws

    func loadDeviceToken(gatewayOrigin: String, role: String) async throws -> StoredDeviceToken?
    func saveDeviceToken(_ token: StoredDeviceToken) async throws
    func deleteDeviceToken(gatewayOrigin: String, role: String) async throws

    func loadBootstrapSecret(gatewayOrigin: String) async throws -> BootstrapSecret?
    func saveBootstrapSecret(_ secret: BootstrapSecret, gatewayOrigin: String) async throws
    func deleteBootstrapSecret(gatewayOrigin: String) async throws
}

public extension CredentialStore {
    /// Loads the device identity, creating and persisting one on first use.
    func loadOrCreateDeviceIdentity() async throws -> DeviceIdentity {
        if let raw = try await loadDeviceKey() {
            return try DeviceIdentity(rawPrivateKey: raw)
        }
        let identity = DeviceIdentity.generate()
        try await saveDeviceKey(identity.rawPrivateKey)
        return identity
    }
}

/// Process-memory store for tests and the mock Gateway mode.
public actor InMemoryCredentialStore: CredentialStore {
    private var deviceKey: Data?
    private var deviceTokens: [String: StoredDeviceToken] = [:]
    private var bootstrapSecrets: [String: BootstrapSecret] = [:]

    public init(deviceKey: Data? = nil) {
        self.deviceKey = deviceKey
    }

    private static func tokenKey(_ origin: String, _ role: String) -> String { "\(origin)|\(role)" }

    public func loadDeviceKey() -> Data? { deviceKey }
    public func saveDeviceKey(_ rawPrivateKey: Data) { deviceKey = rawPrivateKey }
    public func deleteDeviceKey() { deviceKey = nil }

    public func loadDeviceToken(gatewayOrigin: String, role: String) -> StoredDeviceToken? {
        deviceTokens[Self.tokenKey(gatewayOrigin, role)]
    }

    public func saveDeviceToken(_ token: StoredDeviceToken) {
        deviceTokens[Self.tokenKey(token.gatewayOrigin, token.role)] = token
    }

    public func deleteDeviceToken(gatewayOrigin: String, role: String) {
        deviceTokens[Self.tokenKey(gatewayOrigin, role)] = nil
    }

    public func loadBootstrapSecret(gatewayOrigin: String) -> BootstrapSecret? {
        bootstrapSecrets[gatewayOrigin]
    }

    public func saveBootstrapSecret(_ secret: BootstrapSecret, gatewayOrigin: String) {
        bootstrapSecrets[gatewayOrigin] = secret
    }

    public func deleteBootstrapSecret(gatewayOrigin: String) {
        bootstrapSecrets[gatewayOrigin] = nil
    }
}
