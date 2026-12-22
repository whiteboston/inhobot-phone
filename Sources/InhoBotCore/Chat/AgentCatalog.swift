import Foundation

/// The agents Jamie chats with in the app, in display order.
/// Main reaches the rest for them. The Gateway's `agents.list` says which exist; this catalog
/// supplies order and friendly names, and marks agents the Gateway does not
/// report as unavailable instead of hiding them.
public struct AgentCatalogEntry: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let symbolName: String
    public let blurb: String

    public init(id: String, displayName: String, symbolName: String, blurb: String) {
        self.id = id
        self.displayName = displayName
        self.symbolName = symbolName
        self.blurb = blurb
    }
}

public enum AgentCatalog {
    public static let entries: [AgentCatalogEntry] = [
        // The agent id stays "main".
        AgentCatalogEntry(id: "main", displayName: "Chief of Staff", symbolName: "person.crop.circle", blurb: "Chief of staff; reaches the other agents"),
        AgentCatalogEntry(id: "content", displayName: "Content", symbolName: "doc.richtext", blurb: "Blogs, social and content"),
        AgentCatalogEntry(id: "qa", displayName: "Tech", symbolName: "wrench.and.screwdriver", blurb: "All things tech, and anything broken"),
        AgentCatalogEntry(id: "collab", displayName: "Collab", symbolName: "lightbulb", blurb: "Brainstorm partner"),
        AgentCatalogEntry(id: "sales", displayName: "Sales", symbolName: "chart.line.uptrend.xyaxis", blurb: "Leads, outreach and follow-ups"),
        AgentCatalogEntry(id: "nbtx", displayName: "NBTX", symbolName: "storefront", blurb: "Sampletown guide: listings, claims and news"),
        AgentCatalogEntry(id: "books", displayName: "Books", symbolName: "dollarsign.circle", blurb: "Bookkeeping and money"),
        AgentCatalogEntry(id: "digital-pr", displayName: "Digital PR", symbolName: "megaphone", blurb: "Press research and pitch drafts"),
        AgentCatalogEntry(id: "seo-strategist", displayName: "SEO Strategist", symbolName: "magnifyingglass", blurb: "What to do next for search and AI answers"),
    ]

    /// Support handles the Inbox tab's commands (close, spam, trash, draft changes) in the background, in its app
    /// session. It is not a chat: Support only works the Inbox (customer email, in-app chat and social comments), and
    /// its replies to those commands never buzz their phone.
    public static let support = AgentCatalogEntry(id: "support", displayName: "Support", symbolName: "lifepreserver",
                                                  blurb: "Inbox replies, close, spam and trash")

    public static func entry(for agentId: String) -> AgentCatalogEntry? {
        entries.first { $0.id == agentId } ?? (agentId == support.id ? support : nil)
    }

    /// Friendly names for every agent on the Gateway, chat or not (the
    /// Digest and Errors tabs cover all of them).
    private static let knownNames: [(id: String, name: String)] = [
        ("main", "Chief of Staff"), ("content", "Content"), ("qa", "Tech"), ("collab", "Collab"),
        ("sales", "Sales"), ("nbtx", "NBTX"), ("pitch-planner", "Pitch Planner"), ("touches", "Touches"),
        ("support", "Support"), ("inbox", "Inbox"),
        ("social-inbox", "Social inbox"), ("social-replies", "Social replies"),
        ("books", "Books"), ("analyst", "Analytics"), ("digital-pr", "Digital PR"),
        ("seo-strategist", "SEO Strategist"),
    ]

    /// Digest sections that are products, not agents: their numbers come from the daily report.
    public static let products: Set<String> = ["pitch-planner", "touches"]

    public static func displayName(for agentId: String) -> String {
        if let known = knownNames.first(where: { $0.id == agentId }) { return known.name }
        if agentId == "other" { return "Other" }
        return agentId.prefix(1).uppercased() + agentId.dropFirst()
    }

    /// Known agents in a fixed order, unknown ones after them alphabetically.
    public static func sortKey(for agentId: String) -> String {
        if let index = knownNames.firstIndex(where: { $0.id == agentId }) {
            return String(format: "0%03d", index)
        }
        return "1" + agentId
    }
}

/// One row of the agent list the UI shows.
public struct AgentListItem: Sendable, Equatable, Hashable, Identifiable {
    /// The agent's id, or `project:<id>` for a project chat (several can share one agent).
    public var id: String { project.map { "project:" + $0.id } ?? agentId }
    public let agentId: String
    public let displayName: String
    public let symbolName: String
    public let subtitle: String
    /// Main session this chat is bound to (nil when the Gateway lacks the agent).
    public let sessionKey: String?
    public let available: Bool
    public let degraded: Bool
    /// Set for a project chat: its own session with `agentId`.
    public let project: ProjectInfo?

    public init(agentId: String, displayName: String, symbolName: String, subtitle: String, sessionKey: String?, available: Bool,
                degraded: Bool, project: ProjectInfo? = nil) {
        self.agentId = agentId
        self.displayName = displayName
        self.symbolName = symbolName
        self.subtitle = subtitle
        self.sessionKey = sessionKey
        self.available = available
        self.degraded = degraded
        self.project = project
    }

    /// The Drop folder behind the chat's Files button: the project's own, else `Chats/<Name>` (the same names the Mac's
    /// save_reply_md tool uses).
    public var filesFolder: String {
        project?.folder ?? "Chats/" + AgentCatalog.displayName(for: agentId).replacingOccurrences(of: " ", with: "-")
    }

    /// Words the owner sends, as the agent gets them: a project chat adds its one line first.
    public func outgoing(_ text: String) -> String {
        project.map { ProjectChats.outgoing(text, project: $0) } ?? text
    }

    /// The catalog agents, in catalog order, with the Gateway's view of each.
    /// Other Gateway agents are left out on purpose (owner: keep it quiet).
    public static func merge(catalog: [AgentCatalogEntry] = AgentCatalog.entries, roster: AgentsListResult?) -> [AgentListItem] {
        let gatewayAgents = Dictionary((roster?.selectableAgents ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return catalog.map { entry in
            let summary = gatewayAgents[entry.id]
            return AgentListItem(
                agentId: entry.id,
                displayName: entry.displayName,
                symbolName: entry.symbolName,
                subtitle: entry.blurb,
                sessionKey: summary != nil ? roster?.appSessionKey(for: entry.id) : nil,
                available: summary != nil,
                degraded: summary?.status == "degraded"
            )
        }
    }
}
