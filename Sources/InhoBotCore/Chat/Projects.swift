import Foundation

/// A project chat. One agent, its own session (`agent:<agent>:direct:inhobot-phone-project-<id>`), and a folder
/// `~/Drop/<folder>` whose PROJECT.md holds the brief and what the owner decided. The Mac keeps the list (board
/// `projects.py`, `/api/projects`).
public struct ProjectInfo: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let agent: String
    public let agentName: String
    public let folder: String
    public let sessionKey: String

    enum CodingKeys: String, CodingKey {
        case id, name, agent, folder
        case agentName = "agent_name"
        case sessionKey = "session_key"
    }

    public init(id: String, name: String, agent: String, agentName: String, folder: String, sessionKey: String) {
        self.id = id
        self.name = name
        self.agent = agent
        self.agentName = agentName
        self.folder = folder
        self.sessionKey = sessionKey
    }
}

/// An agent a new project can belong to.
public struct ProjectAgent: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// `GET /api/projects`.
public struct ProjectsList: Codable, Sendable, Equatable {
    public var projects: [ProjectInfo]
    public var agents: [ProjectAgent]

    public init(projects: [ProjectInfo], agents: [ProjectAgent]) {
        self.projects = projects
        self.agents = agents
    }
}

/// `POST /api/projects` answer.
public struct ProjectCreated: Codable, Sendable, Equatable {
    public var project: ProjectInfo
}

public enum ProjectChats {
    static let lineStart = "[Project: "

    /// The line the phone puts before each message in a project chat, so the agent reads the brief and keeps to the
    /// project even after its chat was reset or compacted. Same words as the board's `projects.message_prefix`.
    /// How the project line ends, now and before 2026-12-21 (older messages in a chat's history).
    static let lineEnds = ["name the file, never a Mac path.]",
                           "PROJECT.md: read it first, keep to this project, and add anything the owner decides there.]"]

    public static func line(for project: ProjectInfo) -> String {
        "\(lineStart)\(project.name). Its brief and decisions are in ~/Drop/\(project.folder)/PROJECT.md: read it first, "
            + "keep to this project, and add anything the owner decides there. Any file for them to read goes in "
            + "~/Drop/\(project.folder)/ (the owner opens it from the chat's Files button); name the file, never a Mac path.]"
    }

    public static func outgoing(_ text: String, project: ProjectInfo) -> String {
        line(for: project) + "\n" + text
    }

    /// Their message as the owner wrote it: the project line hidden again.
    public static func shownText(_ text: String) -> String {
        guard text.hasPrefix(lineStart), let newline = text.firstIndex(of: "\n"),
              lineEnds.contains(where: { text[..<newline].hasSuffix($0) })
        else { return text }
        return String(text[text.index(after: newline)...])
    }

    /// The chat-list row for a project. Available while its agent is on the Gateway.
    public static func listItem(_ project: ProjectInfo, available: Bool) -> AgentListItem {
        AgentListItem(agentId: project.agent, displayName: project.name, symbolName: "folder",
                      subtitle: project.agentName, sessionKey: project.sessionKey, available: available,
                      degraded: false, project: project)
    }

    /// Sample projects for mock mode.
    public static let samples: [ProjectInfo] = [
        ProjectInfo(id: "substack", name: "Substack", agent: "content", agentName: "Content",
                    folder: "Projects/Substack", sessionKey: "agent:content:direct:inhobot-phone-project-substack"),
        ProjectInfo(id: "nbtx-newsletter", name: "NBTX Newsletter", agent: "nbtx", agentName: "NBTX",
                    folder: "Projects/NBTX-Newsletter", sessionKey: "agent:nbtx:direct:inhobot-phone-project-nbtx-newsletter"),
    ]

    public static let sampleAgents: [ProjectAgent] = [
        ("main", "Chief of Staff"), ("content", "Content"), ("qa", "Tech"), ("collab", "Collab"), ("sales", "Sales"),
        ("books", "Books"), ("digital-pr", "Digital PR"), ("nbtx", "NBTX"), ("analyst", "Analyst"),
    ].map { ProjectAgent(id: $0.0, name: $0.1) }
}
