import Foundation

// `agents.list` result (`AgentsListResultSchema`) and session addressing.

public struct AgentIdentity: Codable, Sendable, Equatable, Hashable {
    public let name: String?
    public let emoji: String?
    public let theme: String?

    public init(name: String? = nil, emoji: String? = nil, theme: String? = nil) {
        self.name = name
        self.emoji = emoji
        self.theme = theme
    }
}

public struct AgentSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let description: String?
    /// `agent` or `system` (only sent to clients advertising `agent-kind`).
    public let kind: String?
    /// `degraded` when the agent's database is not admitting work.
    public let status: String?
    public let identity: AgentIdentity?

    public init(id: String, name: String? = nil, description: String? = nil, kind: String? = nil, status: String? = nil, identity: AgentIdentity? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.kind = kind
        self.status = status
        self.identity = identity
    }

    public var isSystem: Bool { kind == "system" }
}

public struct AgentsListResult: Codable, Sendable, Equatable {
    public let defaultId: String
    /// Main session key segment, e.g. `main`.
    public let mainKey: String
    /// `per-sender` or `global`.
    public let scope: String
    public let agents: [AgentSummary]

    public init(defaultId: String, mainKey: String, scope: String, agents: [AgentSummary]) {
        self.defaultId = defaultId
        self.mainKey = mainKey
        self.scope = scope
        self.agents = agents
    }

    /// Ordinary selectable agents (kind-aware clients hide `system` rows).
    public var selectableAgents: [AgentSummary] { agents.filter { !$0.isSystem } }

    /// The agent's existing main session. Session keys are `agent:<agentId>:<rest>`;
    /// a global-scope Gateway uses the single `global` session instead.
    public func mainSessionKey(for agentId: String) -> String {
        SessionKeys.main(agentId: agentId, mainKey: mainKey, scope: scope)
    }

    /// The app's own chat with this agent (see `SessionKeys.app`).
    public func appSessionKey(for agentId: String) -> String {
        SessionKeys.app(agentId: agentId, scope: scope)
    }
}

public enum SessionKeys {
    /// Segment that names the app's own chats.
    public static let appPeer = "inhobot-phone"

    public static func main(agentId: String, mainKey: String = "main", scope: String = "per-sender") -> String {
        if scope == "global" { return "global" }
        return "agent:\(agentId):\(mainKey)"
    }

    /// The app's own private chat with an agent, separate from its main
    /// session (noise-free, no Slack DMs,
    /// heartbeats or job reports). `direct:<peer>` makes OpenClaw treat it as
    /// a private direct chat: it loads the agent's rules and MEMORY.md and
    /// follows the direct-chat reset policy. A global-scope Gateway has only
    /// the single `global` session.
    public static func app(agentId: String, scope: String = "per-sender") -> String {
        if scope == "global" { return "global" }
        return "agent:\(agentId):direct:\(appPeer)"
    }

    /// Agent id from an `agent:<agentId>:<rest>` key.
    public static func agentId(from sessionKey: String) -> String? {
        let parts = sessionKey.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[0] == "agent", !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }
}

/// `sessions.messages.subscribe` / `unsubscribe` params.
public struct SessionMessagesSubscribeParams: Codable, Sendable, Equatable {
    public var key: String
    public var agentId: String?
    public var subscriptionId: String?

    public init(key: String, agentId: String?, subscriptionId: String?) {
        self.key = key
        self.agentId = agentId
        self.subscriptionId = subscriptionId
    }
}

public struct SessionMessagesUnsubscribeParams: Codable, Sendable, Equatable {
    public var key: String
    public var agentId: String?
    public var subscriptionId: String?

    public init(key: String, agentId: String?, subscriptionId: String?) {
        self.key = key
        self.agentId = agentId
        self.subscriptionId = subscriptionId
    }
}

/// `sessions.create` params (subset of `SessionsCreateParamsSchema`). With
/// `key`, an existing session is adopted unchanged, so calling it again is safe.
/// Without `cwd` it needs only `operator.write`.
public struct SessionsCreateParams: Codable, Sendable, Equatable {
    public var key: String
    public var agentId: String?
    public var displayName: String?

    public init(key: String, agentId: String?, displayName: String?) {
        self.key = key
        self.agentId = agentId
        self.displayName = displayName
    }
}
