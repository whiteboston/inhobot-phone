import Foundation
import LocalAuthentication
import Security

/// Keychain-backed `CredentialStore` for the app.
///
/// Every item (device key, device token, bootstrap secret) is a generic
/// password with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` plus a
/// biometry access control, so it never syncs, never restores to another
/// device, and can only be read after Face ID. Reads pass the `LAContext` that
/// already passed the app's open gate so the user sees one Face ID prompt.
///
/// Not unit-tested: biometry-protected items need a signed app on a device.
public final class KeychainCredentialStore: CredentialStore, @unchecked Sendable {
    public enum Protection: Sendable {
        /// Face ID only, invalidated if Face ID enrollment changes (re-pair then).
        case biometryCurrentSet
        /// Face ID, or the device passcode as fallback.
        case biometryOrPasscode

        var flags: SecAccessControlCreateFlags {
            switch self {
            case .biometryCurrentSet: return [.biometryCurrentSet]
            case .biometryOrPasscode: return [.biometryCurrentSet, .or, .devicePasscode]
            }
        }
    }

    public enum KeychainError: Error, Equatable {
        case accessControl(String)
        case unexpectedStatus(OSStatus)
        case corruptItem(String)
    }

    private let service: String
    private let protection: Protection
    private let authenticationContext: @Sendable () -> LAContext?

    /// - Parameters:
    ///   - service: Keychain service name, e.g. the bundle id.
    ///   - protection: access control for every item.
    ///   - authenticationContext: returns the `LAContext` that passed the app gate.
    public init(
        service: String,
        protection: Protection = .biometryCurrentSet,
        authenticationContext: @escaping @Sendable () -> LAContext?
    ) {
        self.service = service
        self.protection = protection
        self.authenticationContext = authenticationContext
    }

    // MARK: Accounts

    private static let deviceKeyAccount = "device-key.ed25519"
    private static func deviceTokenAccount(_ origin: String, _ role: String) -> String { "device-token|\(origin)|\(role)" }
    private static func bootstrapAccount(_ origin: String) -> String { "bootstrap|\(origin)" }

    // MARK: CredentialStore

    public func loadDeviceKey() async throws -> Data? {
        try read(account: Self.deviceKeyAccount)
    }

    public func saveDeviceKey(_ rawPrivateKey: Data) async throws {
        try write(account: Self.deviceKeyAccount, data: rawPrivateKey)
    }

    public func deleteDeviceKey() async throws {
        try delete(account: Self.deviceKeyAccount)
    }

    public func loadDeviceToken(gatewayOrigin: String, role: String) async throws -> StoredDeviceToken? {
        guard let data = try read(account: Self.deviceTokenAccount(gatewayOrigin, role)) else { return nil }
        do {
            return try JSONDecoder().decode(StoredDeviceToken.self, from: data)
        } catch {
            throw KeychainError.corruptItem("device token")
        }
    }

    public func saveDeviceToken(_ token: StoredDeviceToken) async throws {
        let data = try JSONEncoder().encode(token)
        try write(account: Self.deviceTokenAccount(token.gatewayOrigin, token.role), data: data)
    }

    public func deleteDeviceToken(gatewayOrigin: String, role: String) async throws {
        try delete(account: Self.deviceTokenAccount(gatewayOrigin, role))
    }

    public func loadBootstrapSecret(gatewayOrigin: String) async throws -> BootstrapSecret? {
        guard let data = try read(account: Self.bootstrapAccount(gatewayOrigin)) else { return nil }
        do {
            return try JSONDecoder().decode(BootstrapSecret.self, from: data)
        } catch {
            throw KeychainError.corruptItem("bootstrap secret")
        }
    }

    public func saveBootstrapSecret(_ secret: BootstrapSecret, gatewayOrigin: String) async throws {
        let data = try JSONEncoder().encode(secret)
        try write(account: Self.bootstrapAccount(gatewayOrigin), data: data)
    }

    public func deleteBootstrapSecret(gatewayOrigin: String) async throws {
        try delete(account: Self.bootstrapAccount(gatewayOrigin))
    }

    // MARK: Other named secrets (the Ops board session)

    public func loadSecret(named name: String) async throws -> Data? {
        try read(account: "secret|\(name)")
    }

    public func saveSecret(_ data: Data, named name: String) async throws {
        try write(account: "secret|\(name)", data: data)
    }

    public func deleteSecret(named name: String) async throws {
        try delete(account: "secret|\(name)")
    }

    // MARK: Keychain primitives

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    private func accessControl() throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        guard let control = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            protection.flags,
            &error
        ) else {
            let message = error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown"
            throw KeychainError.accessControl(message)
        }
        return control
    }

    private func read(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context = authenticationContext() {
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func write(account: String, data: Data) throws {
        try delete(account: account)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessControl as String] = try accessControl()
        if let context = authenticationContext() {
            query[kSecUseAuthenticationContext as String] = context
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    private func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
