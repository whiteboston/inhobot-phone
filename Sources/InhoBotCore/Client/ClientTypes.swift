import Foundation

/// A validated Gateway URL. Plain `ws://` is only accepted for loopback, so a
/// token is never sent in cleartext. The Gateway is reached over Tailscale
/// Serve (`wss://<mac>.<tailnet>.ts.net`).
public struct GatewayEndpoint: Sendable, Equatable {
    public enum ValidationError: Error, Equatable {
        case unsupportedScheme(String)
        case missingHost
        case cleartextToRemoteHost(String)
    }

    public let url: URL

    public init(url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw ValidationError.unsupportedScheme(url.scheme ?? "")
        }
        guard let host = url.host, !host.isEmpty else { throw ValidationError.missingHost }
        if scheme == "ws" && !GatewayEndpoint.isLoopback(host) {
            throw ValidationError.cleartextToRemoteHost(host)
        }
        self.url = url
    }

    public init(string: String) throws {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ValidationError.missingHost
        }
        try self.init(url: url)
    }

    /// Credentials are keyed by origin (`scheme://host[:port]`); tokens never cross origins.
    public var origin: String {
        let scheme = url.scheme?.lowercased() ?? "wss"
        let host = url.host?.lowercased() ?? ""
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    public var isTLS: Bool { url.scheme?.lowercased() == "wss" }

    static func isLoopback(_ host: String) -> Bool {
        let h = host.lowercased()
        return h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "[::1]"
    }
}

/// Exponential backoff with jitter. Defaults match the reference client
/// (1 s initial, 30 s max).
public struct ReconnectPolicy: Sendable, Equatable {
    public var initialDelay: Duration
    public var maxDelay: Duration
    public var multiplier: Double
    /// Fraction of the delay randomised in both directions (0.2 = ±20 %).
    public var jitter: Double

    public init(
        initialDelay: Duration = GatewayProtocol.initialReconnectDelay,
        maxDelay: Duration = GatewayProtocol.maxReconnectDelay,
        multiplier: Double = 2,
        jitter: Double = 0.2
    ) {
        self.initialDelay = initialDelay
        self.maxDelay = maxDelay
        self.multiplier = multiplier
        self.jitter = jitter
    }

    /// Delay before reconnect attempt `attempt` (1-based). `random` is in [0, 1).
    public func delay(forAttempt attempt: Int, random: Double) -> Duration {
        let base = initialDelay.seconds * pow(multiplier, Double(max(0, attempt - 1)))
        let capped = min(base, maxDelay.seconds)
        let factor = 1 - jitter + 2 * jitter * min(max(random, 0), 1)
        let jittered = min(capped * factor, maxDelay.seconds)
        return .milliseconds(Int64((max(jittered, 0) * 1000).rounded()))
    }
}

extension Duration {
    var seconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

public struct GatewayConnectionInfo: Sendable, Equatable {
    public let connId: String
    public let serverVersion: String
    public let protocolVersion: Int
    public let role: String
    public let scopes: [String]
    public let capabilities: [String]
    /// `hello-ok.policy.attachments`: the photo size limit for `chat.send`.
    public var attachmentPolicy: AttachmentPolicy? = nil
}

/// Pending device pairing: approve on the Mac with
/// `openclaw devices approve <requestId>` after checking the device id.
public struct PairingRequest: Sendable, Equatable {
    public let requestId: String?
    public let deviceId: String
    /// True while the client keeps retrying by itself (or keeps a socket open
    /// waiting for `device.pair.resolved`).
    public let autoRetrying: Bool
}

/// Problems that need a person; automatic reconnect pauses until `reconnectNow()`.
public enum GatewayAttention: Sendable, Equatable {
    case authRejected(code: String?, message: String)
    case scopeMismatch(message: String)
    case pairingRejected(decision: String)
    case deviceAuth(code: String, message: String)
    case protocolMismatch(message: String)
    case credentialStore(message: String)
    case handshake(message: String)
}

public enum GatewayConnectionState: Sendable, Equatable {
    case idle
    case connecting(attempt: Int)
    case connected(GatewayConnectionInfo)
    case waitingToReconnect(attempt: Int, delay: Duration, lastError: String?)
    case pairingRequired(PairingRequest)
    case needsAttention(GatewayAttention)
    case stopped

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    /// Paused states do not retry on their own.
    public var isPaused: Bool {
        switch self {
        case .needsAttention: return true
        case .pairingRequired(let request): return !request.autoRetrying
        default: return false
        }
    }
}

public enum GatewayClientError: Error, Sendable, Equatable {
    case notConnected
    case connectionLost
    case stopped
    case timeout(method: String)
    case payloadTooLarge(bytes: Int, limit: Int)
    case server(GatewayErrorShape)
    case decoding(String)
}

/// An event frame delivered to subscribers.
public struct GatewayEvent: Sendable, Equatable {
    public let name: String
    public let payload: JSONValue?
    /// Outer per-connection sequence (resets with every connection).
    public let seq: Int?

    public init(name: String, payload: JSONValue?, seq: Int?) {
        self.name = name
        self.payload = payload
        self.seq = seq
    }

    public func decodePayload<T: Decodable>(_ type: T.Type) throws -> T {
        guard let payload else { throw GatewayClientError.decoding("\(name): missing payload") }
        return try WireCoding.decode(T.self, from: payload)
    }
}

/// Static identity and behaviour of the client.
public struct GatewayClientConfiguration: Sendable {
    public var endpoint: GatewayEndpoint
    public var client: ConnectClientInfo
    public var role: String
    public var scopes: [String]
    public var caps: [String]
    public var locale: String?
    public var userAgent: String?
    public var requestTimeout: Duration
    public var connectTimeout: Duration
    public var reconnectPolicy: ReconnectPolicy
    /// Delete the one-time shared token/password once a device token is issued.
    public var discardBootstrapSecretAfterPairing: Bool

    public init(
        endpoint: GatewayEndpoint,
        client: ConnectClientInfo,
        role: String = "operator",
        scopes: [String] = OperatorScope.phase1,
        caps: [String] = GatewayClientCapability.phase1,
        locale: String? = Locale.current.identifier,
        userAgent: String? = nil,
        requestTimeout: Duration = GatewayProtocol.defaultRequestTimeout,
        connectTimeout: Duration = GatewayProtocol.defaultConnectTimeout,
        reconnectPolicy: ReconnectPolicy = ReconnectPolicy(),
        discardBootstrapSecretAfterPairing: Bool = true
    ) {
        self.endpoint = endpoint
        self.client = client
        self.role = role
        self.scopes = scopes
        self.caps = caps
        self.locale = locale
        self.userAgent = userAgent
        self.requestTimeout = requestTimeout
        self.connectTimeout = connectTimeout
        self.reconnectPolicy = reconnectPolicy
        self.discardBootstrapSecretAfterPairing = discardBootstrapSecretAfterPairing
    }

    /// Identity for the iPhone app. `client.id` must be a value the Gateway
    /// knows; `openclaw-ios` + `ui` is the native operator UI identity.
    /// (Open question for Phase 0: confirm with Tech, see README.)
    public static func iPhoneApp(endpoint: GatewayEndpoint, appVersion: String, instanceId: String?) -> GatewayClientConfiguration {
        GatewayClientConfiguration(
            endpoint: endpoint,
            client: ConnectClientInfo(
                id: GatewayClientID.iosApp.rawValue,
                displayName: "InhoBot Phone",
                version: appVersion,
                platform: "ios",
                deviceFamily: "iPhone",
                mode: GatewayClientMode.ui.rawValue,
                instanceId: instanceId
            ),
            userAgent: "inhobot-phone/\(appVersion)"
        )
    }
}
