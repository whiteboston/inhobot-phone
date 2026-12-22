import Foundation

/// Wire-protocol facts this client was written and tested against.
///
/// Sources (read-only, local install of the running Gateway):
/// `docs/gateway/protocol/*.md`, `docs/gateway/clients.md`, and the shipped
/// `dist/` bundle of OpenClaw 2026.12.11 for exact field names where the docs
/// only name a schema.
public enum GatewayProtocol {
    /// OpenClaw release this client is pinned to. Re-test before upgrading.
    public static let pinnedOpenClawVersion = "2026.12.11"

    /// Current wire version. Operator clients must negotiate exactly v4
    /// (`minProtocol: 4`, `maxProtocol: 4`); only nodes get the N-1 window.
    public static let version = 4

    /// Pre-handshake frame cap (`MAX_PREAUTH_PAYLOAD_BYTES`).
    public static let maxPreauthPayloadBytes = 64 * 1024

    /// Default server payload cap before `hello-ok.policy.maxPayload` is known.
    public static let defaultMaxPayloadBytes = 25 * 1024 * 1024

    /// Reference-client defaults from `docs/gateway/protocol/versioning.md`.
    public static let defaultRequestTimeout: Duration = .seconds(30)
    public static let defaultConnectTimeout: Duration = .seconds(30)
    public static let defaultTickInterval: Duration = .seconds(30)
    public static let initialReconnectDelay: Duration = .seconds(1)
    public static let maxReconnectDelay: Duration = .seconds(30)

    /// Close code the reference client uses when ticks stop arriving.
    public static let tickTimeoutCloseCode = 4000
}

/// Client identity values. `client.id` and `client.mode` are closed enums on the
/// Gateway (`GATEWAY_CLIENT_IDS`, `GATEWAY_CLIENT_MODES`); an unknown value fails
/// schema validation, so a third-party app has to pick an existing one.
public enum GatewayClientID: String, Sendable, Codable, CaseIterable {
    case iosApp = "openclaw-ios"
    case webchat = "webchat"
    case webchatUI = "webchat-ui"
    case gatewayClient = "gateway-client"
    case test = "test"
}

public enum GatewayClientMode: String, Sendable, Codable, CaseIterable {
    case ui = "ui"
    case webchat = "webchat"
    case backend = "backend"
    case test = "test"
}

/// Operator scopes this app may request. Least privilege: never `operator.admin`
/// from the phone (plan, Phase 0 step 4).
public enum OperatorScope {
    public static let read = "operator.read"
    public static let write = "operator.write"
    public static let approvals = "operator.approvals"
    public static let admin = "operator.admin"

    /// Phase 1 needs history (read) and `chat.send` (write) only.
    public static let phase1: [String] = [read, write]
}

/// Client capabilities this app actually implements (`connect.params.caps`).
public enum GatewayClientCapability {
    /// We render assistant text only from `chat` events.
    public static let chatOnlyAssistantText = "chat-only-assistant-text"
    /// Deltas only for sessions we subscribed to with `sessions.messages.subscribe`;
    /// final/error/aborted still arrive for every visible session.
    public static let sessionScopedStreamDeltas = "session-scoped-stream-deltas"
    /// We understand `kind: "system"` agent rows and hide them from the picker.
    public static let agentKind = "agent-kind"

    public static let phase1: [String] = [chatOnlyAssistantText, sessionScopedStreamDeltas, agentKind]
}
