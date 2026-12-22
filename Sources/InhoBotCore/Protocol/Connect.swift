import Foundation

// Handshake models. Field names follow `ConnectParamsSchema` / `HelloOkSchema`
// (docs/gateway/protocol/handshake.md, confirmed against the 2026.12.11 bundle).
// Only the fields this client sends or reads are modelled; unknown hello fields
// are ignored by `Decodable`.

/// `connect.challenge` event payload: `{ nonce, ts }`.
public struct ConnectChallenge: Codable, Sendable, Equatable {
    public let nonce: String
    /// Gateway time in ms; must be echoed as `device.signedAt`.
    public let ts: Int64

    public init(nonce: String, ts: Int64) {
        self.nonce = nonce
        self.ts = ts
    }
}

public struct ConnectClientInfo: Codable, Sendable, Equatable {
    public var id: String
    public var displayName: String?
    public var version: String
    public var platform: String
    public var deviceFamily: String?
    public var modelIdentifier: String?
    public var mode: String
    public var instanceId: String?

    public init(
        id: String,
        displayName: String? = nil,
        version: String,
        platform: String,
        deviceFamily: String? = nil,
        modelIdentifier: String? = nil,
        mode: String,
        instanceId: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.version = version
        self.platform = platform
        self.deviceFamily = deviceFamily
        self.modelIdentifier = modelIdentifier
        self.mode = mode
        self.instanceId = instanceId
    }
}

/// `connect.params.auth`. The shared Gateway token goes in `token`, a stored
/// per-device token in `deviceToken` (reference `buildGatewayConnectAuth`).
public struct ConnectAuth: Codable, Sendable, Equatable {
    public var token: String?
    public var deviceToken: String?
    public var password: String?
    public var bootstrapToken: String?

    public init(token: String? = nil, deviceToken: String? = nil, password: String? = nil, bootstrapToken: String? = nil) {
        self.token = token
        self.deviceToken = deviceToken
        self.password = password
        self.bootstrapToken = bootstrapToken
    }

    /// The token the Gateway binds into the signature check:
    /// `auth.token ?? auth.deviceToken ?? auth.bootstrapToken ?? ""`.
    public var signatureToken: String? { token ?? deviceToken ?? bootstrapToken }

    public var isEmpty: Bool { token == nil && deviceToken == nil && password == nil && bootstrapToken == nil }
}

/// Signed device proof: `{ id, publicKey, signature, signedAt, nonce }`.
public struct DeviceProof: Codable, Sendable, Equatable {
    public let id: String
    /// Raw 32-byte Ed25519 public key, base64url without padding.
    public let publicKey: String
    /// Ed25519 signature over the v3 payload, base64url without padding.
    public let signature: String
    public let signedAt: Int64
    public let nonce: String

    public init(id: String, publicKey: String, signature: String, signedAt: Int64, nonce: String) {
        self.id = id
        self.publicKey = publicKey
        self.signature = signature
        self.signedAt = signedAt
        self.nonce = nonce
    }
}

public struct ConnectParams: Codable, Sendable, Equatable {
    public var minProtocol: Int
    public var maxProtocol: Int
    public var client: ConnectClientInfo
    public var role: String
    public var scopes: [String]
    public var caps: [String]
    public var auth: ConnectAuth?
    public var locale: String?
    public var userAgent: String?
    public var device: DeviceProof?

    public init(
        minProtocol: Int = GatewayProtocol.version,
        maxProtocol: Int = GatewayProtocol.version,
        client: ConnectClientInfo,
        role: String,
        scopes: [String],
        caps: [String],
        auth: ConnectAuth?,
        locale: String?,
        userAgent: String?,
        device: DeviceProof?
    ) {
        self.minProtocol = minProtocol
        self.maxProtocol = maxProtocol
        self.client = client
        self.role = role
        self.scopes = scopes
        self.caps = caps
        self.auth = auth
        self.locale = locale
        self.userAgent = userAgent
        self.device = device
    }
}

// MARK: - hello-ok

public struct HelloServerInfo: Codable, Sendable, Equatable {
    public let version: String
    public let connId: String
    public let commit: String?
}

public struct HelloFeatures: Codable, Sendable, Equatable {
    public let methods: [String]
    public let events: [String]
    public let capabilities: [String]?
}

public struct HelloAuth: Codable, Sendable, Equatable {
    public let role: String
    public let scopes: [String]
    /// Present when the Gateway issued or re-issued a device token.
    public let deviceToken: String?
}

public struct AttachmentPolicy: Codable, Sendable, Equatable {
    public let maxBytes: Int
    public let maxImageBytes: Int
}

public struct HelloPolicy: Codable, Sendable, Equatable {
    public let maxPayload: Int
    public let maxBufferedBytes: Int
    public let tickIntervalMs: Int
    public let attachments: AttachmentPolicy?
}

public struct HelloOk: Codable, Sendable, Equatable {
    public let type: String
    public let `protocol`: Int
    public let server: HelloServerInfo
    public let features: HelloFeatures
    public let snapshot: JSONValue?
    public let auth: HelloAuth
    public let policy: HelloPolicy

    /// Whether the server echoed a capability (`hello-ok.features.capabilities`).
    /// Absent means "unknown": keep existing behaviour.
    public func advertises(_ capability: String) -> Bool {
        features.capabilities?.contains(capability) ?? false
    }
}

/// `device.pair.resolved` event payload (sent on a socket kept open with
/// `waitForResolution: true`).
public struct DevicePairResolved: Codable, Sendable, Equatable {
    public let requestId: String?
    public let deviceId: String?
    /// `approved`, `rejected` or `expired`.
    public let decision: String
}
