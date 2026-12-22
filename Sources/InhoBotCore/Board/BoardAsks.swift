import Foundation

// Owner asks from agents: every agent ask becomes an item in the app, never a chat message, so the app can replace
// Slack. An agent puts one approval or decision on their Feed (the board's owner_asks.py, `GET /api/asks`); the owner answers
// with one tap (`POST /api/asks/answer`), which the board saves as their signed receipt and then wakes the agent to read
// it.

/// One agent's ask on their Feed.
public struct AgentAsk: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let agent: String
    public let agentName: String
    public let group: String
    public let title: String
    public let body: String
    public let options: [String]
    /// Options that send, publish, spend or can't be undone: confirm first.
    public let confirm: [String]
    public let confirmText: String
    public let version: Int
    public let createdAt: Date?
    public let updatedAt: Date?
    public let expiresAt: Date?
    /// The board card id of the post or blog this ask is about: the card shows its picture and a See the post button.
    public let post: String?

    public init?(json: JSONValue) {
        let id = json.str("id")
        let options = (json["options"]?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
        guard id.hasPrefix("ask-"), !json.str("title").isEmpty, (1...4).contains(options.count),
              let version = json["version"]?.int64Value else { return nil }
        self.id = id
        agent = json.str("agent")
        agentName = FeedFilter.agentName(agent, board: json.str("agent_name"))
        group = FeedFilter.group(json.str("group"), agent: agent)
        title = json.str("title")
        body = json.str("body")
        self.options = options
        confirm = (json["confirm"]?.arrayValue ?? []).compactMap(\.stringValue)
        confirmText = json.str("confirm_text")
        self.version = Int(version)
        createdAt = BoardFeedRules.time(json.str("created_at"))
        updatedAt = BoardFeedRules.time(json.str("updated_at"))
        expiresAt = BoardFeedRules.time(json.str("expires_at"))
        post = json.str("post").isEmpty ? nil : json.str("post")
    }

    public func needsConfirm(_ option: String) -> Bool { confirm.contains(option) }

    /// This card, to take into the agent's chat.
    public var reference: CardReference { CardReference(id: id, title: title, agent: agent, agentName: agentName) }

    public static func list(_ json: JSONValue) -> [AgentAsk] {
        (json["asks"]?.arrayValue ?? []).compactMap(AgentAsk.init(json:))
    }
}

/// A Feed card taken into its agent's chat. The id lets the agent find the card.
public struct CardReference: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let agent: String
    public let agentName: String

    public init(id: String, title: String, agent: String, agentName: String) {
        self.id = id
        self.title = title
        self.agent = agent
        self.agentName = agentName
    }

    /// Their note about the card, as the agent gets it.
    public func message(note: String) -> String {
        "About the Feed card “\(title)” (\(id)):" + (note.isEmpty ? "" : "\n\n" + note)
    }
}

/// What a board action their tap started did: today only the NBTX newsletter's save to Resend. Shown on their Feed until
/// the owner taps OK.
public struct AgentAskResult: Sendable, Equatable, Hashable, Identifiable {
    public enum State: String, Sendable { case running, done, failed }
    public let id: String
    public let agent: String
    public let agentName: String
    public let group: String
    public let title: String
    public let answer: String
    public let state: State
    public let message: String
    public let link: URL?

    public init?(json: JSONValue) {
        let id = json.str("id")
        guard id.hasPrefix("ask-"), let state = State(rawValue: json.str("state")) else { return nil }
        self.id = id
        agent = json.str("agent")
        agentName = FeedFilter.agentName(agent, board: json.str("agent_name"))
        group = FeedFilter.group(json.str("group"), agent: agent)
        title = json.str("title")
        answer = json.str("answer")
        self.state = state
        message = json.str("message")
        // Only an https link opens (it goes to Safari).
        link = URL(string: json.str("link")).flatMap { $0.scheme == "https" ? $0 : nil }
    }
}

/// `/api/asks`: open asks and the results the owner hasn't OK'd.
public struct AgentAskFeed: Sendable, Equatable {
    public var asks: [AgentAsk]
    public var results: [AgentAskResult]

    public init(json: JSONValue) {
        asks = AgentAsk.list(json)
        results = (json["results"]?.arrayValue ?? []).compactMap(AgentAskResult.init(json:))
    }
}

/// The Feed's filter row: All, plus one choice per group that has items now. Groups follow who handles the item.
public enum FeedFilter {
    public static let all = "All"
    /// Display order; anything else follows alphabetically.
    public static let order = ["Content", "NBTX", "Sales", "Inbox", "Tech", "Chief of Staff", "Books", "Digital PR", "Analyst", "Collab"]

    /// The board still says "Main" for the main agent's group and name; the app calls it Chief of Staff.
    public static func group(_ board: String, agent: String) -> String {
        if board.isEmpty { return group(forAgent: agent) }
        return board == "Main" ? AgentCatalog.displayName(for: "main") : board
    }

    public static func agentName(_ agent: String, board: String) -> String {
        agent == "main" || board.isEmpty ? AgentCatalog.displayName(for: agent) : board
    }

    /// The group of an agent's items (questions and asks): Support works the Inbox, qa is Tech.
    public static func group(forAgent agent: String) -> String {
        switch agent {
        case "support", "inbox", "social-inbox", "social-replies": return "Inbox"
        case "qa": return "Tech"
        case "nbtx": return "NBTX"
        case "analyst": return "Analyst"
        default: return AgentCatalog.displayName(for: agent)
        }
    }

    /// Board review cards and content owner asks are Content's (blogs too).
    public static let contentGroup = "Content"
    public static let salesGroup = "Sales"
    public static let inboxGroup = "Inbox"

    /// The choices to show, with counts, in display order: nil when there is only one group (no filter then).
    public static func choices(_ groups: [String]) -> [(name: String, count: Int)]? {
        var counts: [String: Int] = [:]
        for group in groups { counts[group, default: 0] += 1 }
        guard counts.count > 1 else { return nil }
        let rank: (String) -> (Int, String) = { name in (order.firstIndex(of: name) ?? order.count, name) }
        let sorted = counts.keys.sorted { rank($0) < rank($1) }
        return [(all, groups.count)] + sorted.map { ($0, counts[$0] ?? 0) }
    }

    /// The remembered choice, or All when it has nothing now.
    public static func current(_ saved: String, in groups: [String]) -> String {
        saved == all || !groups.contains(saved) || Set(groups).count < 2 ? all : saved
    }
}
