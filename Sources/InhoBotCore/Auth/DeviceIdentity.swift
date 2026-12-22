import CryptoKit
import Foundation

/// The phone's Gateway device identity: an Ed25519 key pair.
///
/// Wire facts (OpenClaw 2026.12.11, `src/infra/ed25519-signature.ts`,
/// `src/infra/device-identity.ts`, `packages/gateway-client/src/device-auth.ts`):
/// - `device.id` = lowercase hex SHA-256 of the raw 32-byte public key.
/// - `device.publicKey` = raw 32-byte public key, base64url without padding.
/// - `device.signature` = Ed25519 signature over the UTF-8 v3 payload, base64url.
/// - v3 payload = `v3|deviceId|clientId|clientMode|role|scopes(,)|signedAtMs|token|nonce|platform|deviceFamily`
///   with `platform`/`deviceFamily` trimmed and ASCII-lowercased.
public struct DeviceIdentity: Sendable {
    private let privateKey: Curve25519.Signing.PrivateKey

    public init(privateKey: Curve25519.Signing.PrivateKey) {
        self.privateKey = privateKey
    }

    /// Restores an identity from the raw 32-byte private key kept in the Keychain.
    public init(rawPrivateKey: Data) throws {
        self.privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: rawPrivateKey)
    }

    public static func generate() -> DeviceIdentity {
        DeviceIdentity(privateKey: Curve25519.Signing.PrivateKey())
    }

    /// Raw private key bytes, for the credential store only. Never log this.
    public var rawPrivateKey: Data { privateKey.rawRepresentation }

    public var rawPublicKey: Data { privateKey.publicKey.rawRepresentation }

    public var publicKeyBase64URL: String { Base64URL.encode(rawPublicKey) }

    /// Device id the Gateway derives from the public key.
    public var deviceId: String { DeviceIdentity.deviceId(forRawPublicKey: rawPublicKey) }

    public static func deviceId(forRawPublicKey raw: Data) -> String {
        SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined()
    }

    public func sign(_ payload: String) throws -> String {
        let signature = try privateKey.signature(for: Data(payload.utf8))
        return Base64URL.encode(signature)
    }

    /// Builds the signed `connect.params.device` proof for a challenge.
    public func proof(for fields: DeviceAuthFields) throws -> DeviceProof {
        precondition(fields.deviceId == deviceId, "device id must come from this identity")
        let payload = DeviceAuthPayload.v3(fields)
        return DeviceProof(
            id: deviceId,
            publicKey: publicKeyBase64URL,
            signature: try sign(payload),
            signedAt: fields.signedAtMs,
            nonce: fields.nonce
        )
    }

    /// Verifies a base64url signature for a base64url public key (used by the
    /// mock Gateway and tests; mirrors the Gateway's `verifyEd25519Signature`).
    public static func verify(signatureBase64URL: String, payload: String, publicKeyBase64URL: String) -> Bool {
        guard
            let rawKey = Base64URL.decode(publicKeyBase64URL),
            let signature = Base64URL.decode(signatureBase64URL),
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey)
        else { return false }
        return key.isValidSignature(signature, for: Data(payload.utf8))
    }
}

/// Inputs to the signed device-auth payload.
public struct DeviceAuthFields: Sendable, Equatable {
    public var deviceId: String
    public var clientId: String
    public var clientMode: String
    public var role: String
    public var scopes: [String]
    public var signedAtMs: Int64
    /// `auth.token ?? auth.deviceToken ?? auth.bootstrapToken`, or nil.
    public var token: String?
    public var nonce: String
    public var platform: String?
    public var deviceFamily: String?

    public init(
        deviceId: String,
        clientId: String,
        clientMode: String,
        role: String,
        scopes: [String],
        signedAtMs: Int64,
        token: String?,
        nonce: String,
        platform: String?,
        deviceFamily: String?
    ) {
        self.deviceId = deviceId
        self.clientId = clientId
        self.clientMode = clientMode
        self.role = role
        self.scopes = scopes
        self.signedAtMs = signedAtMs
        self.token = token
        self.nonce = nonce
        self.platform = platform
        self.deviceFamily = deviceFamily
    }
}

public enum DeviceAuthPayload {
    /// `buildDeviceAuthPayloadV3` (preferred by the Gateway; binds platform and
    /// device family in addition to the v2 fields).
    public static func v3(_ f: DeviceAuthFields) -> String {
        [
            "v3",
            f.deviceId,
            f.clientId,
            f.clientMode,
            f.role,
            f.scopes.joined(separator: ","),
            String(f.signedAtMs),
            f.token ?? "",
            f.nonce,
            normalizeMetadata(f.platform),
            normalizeMetadata(f.deviceFamily),
        ].joined(separator: "|")
    }

    /// `normalizeDeviceMetadataForAuth`: trim, then lowercase ASCII A-Z only.
    public static func normalizeMetadata(_ value: String?) -> String {
        guard let value else { return "" }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(String.UnicodeScalarView(trimmed.unicodeScalars.map { scalar in
            if scalar.value >= 65 && scalar.value <= 90, let lower = Unicode.Scalar(scalar.value + 32) {
                return lower
            }
            return scalar
        }))
    }
}

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 { base64 += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: base64)
    }
}
