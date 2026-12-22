import Foundation

/// Something an agent sent them to read (More > Reports) or that broke (Errors). The board keeps them (`GET
/// /api/reports`), for their sign-in only.
public struct AgentPost: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let at: String
    public let agent: String
    public let agentName: String
    public let title: String
    public let summary: String
    public let hasText: Bool
    /// What Tech did about a problem ("waiting", "needs_owner"; a fixed one leaves the list), and its line for them.
    public let techStatus: String?
    public let techNote: String?

    enum CodingKeys: String, CodingKey {
        case id, at, agent, title, summary
        case techStatus = "tech_status"
        case techNote = "tech_note"
        case agentName = "agent_name"
        case hasText = "has_text"
    }

    public init(id: String, at: String, agent: String, agentName: String, title: String, summary: String = "", hasText: Bool = true,
                techStatus: String? = nil, techNote: String? = nil) {
        self.id = id
        self.at = at
        self.agent = agent
        self.agentName = agentName
        self.title = title
        self.summary = summary
        self.hasText = hasText
        self.techStatus = techStatus
        self.techNote = techNote
    }

    public var date: Date? { ISO8601DateFormatter().date(from: at) }

    /// What Tech gets when the owner sends a problem over.
    public var techMessage: String {
        "Please fix this, or tell me in one line why it can wait. From \(agentName): \(title)" + (summary.isEmpty ? "" : "\n\n\(summary)")
    }
}

/// What Tech is doing about an error it picked up by itself. Keyed on the Mac by the error: "check:<id>",
/// "row:<agent>/<label>", "post:…", "blog:…", "job:<id>", "work:<repo>".
public struct TechNote: Codable, Sendable, Hashable {
    /// working, fixed, waiting or needs_owner.
    public let status: String
    public let note: String

    public init(status: String, note: String = "") {
        self.status = status
        self.note = note
    }

    /// Only this one waits for them; the red number leaves the others out.
    public var needsHer: Bool { status == "needs_owner" }

    public var line: String {
        switch status {
        case "working": "Tech is on it"
        case "fixed": note.isEmpty ? "Tech fixed it" : "Tech fixed it: \(note)"
        case "needs_owner": note.isEmpty ? "Tech needs you" : "Tech needs you: \(note)"
        default: note.isEmpty ? "Tech is waiting on it" : "Tech: \(note)"
        }
    }
}

public struct AgentPosts: Codable, Sendable, Equatable {
    public let reports: [AgentPost]
    public let problems: [AgentPost]
    /// nil from an older board.
    public let tech: [String: TechNote]?

    public init(reports: [AgentPost] = [], problems: [AgentPost] = [], tech: [String: TechNote]? = nil) {
        self.reports = reports
        self.problems = problems
        self.tech = tech
    }

    /// Reports under a heading per day, newest first: "Today", "Yesterday", "Sat Dec 19".
    public static func days(_ posts: [AgentPost], now: Date = Date(), timeZone: TimeZone = TimeZone(identifier: "America/Chicago") ?? .current)
        -> [(title: String, posts: [AgentPost])] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE MMM d"
        let today = calendar.startOfDay(for: now)
        var days: [(title: String, posts: [AgentPost])] = []
        for post in posts.sorted(by: { ($0.at, $0.id) > ($1.at, $1.id) }) {
            let title: String
            if let date = post.date {
                switch calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 99 {
                case ...0: title = "Today"
                case 1: title = "Yesterday"
                default: title = formatter.string(from: date)
                }
            } else { title = "Earlier" }
            if days.last?.title == title { days[days.count - 1].posts.append(post) } else { days.append((title, [post])) }
        }
        return days
    }

    public static let sample = AgentPosts(
        reports: [
            AgentPost(id: "20261221140000-aaaaaaaaaaaa", at: "2026-12-21T14:00:00+00:00", agent: "analyst", agentName: "Analytics",
                      title: "Pitch Planner daily, Dec 20", summary: "3 signups, 1 trial, no cancellations."),
            AgentPost(id: "20261219150000-bbbbbbbbbbbb", at: "2026-12-19T15:00:00+00:00", agent: "sales", agentName: "Sales",
                      title: "Weekly sales outreach", summary: "40 emails sent, 5 replies, 1 wants a call."),
        ],
        problems: [
            AgentPost(id: "20261221180000-cccccccccccc", at: "2026-12-21T18:00:00+00:00", agent: "qa", agentName: "Tech",
                      title: "Site C's blog is stalled", summary: "Its second review stopped halfway. The next run finishes it.",
                      techStatus: "waiting", techNote: "Checked it: the review picks up again after midnight."),
        ],
        tech: ["check:openclaw-guard": TechNote(status: "working"),
               "row:content/Stuck": TechNote(status: "waiting", note: "The missing picture is being made. It posts at 7 PM.")])
    public static let sampleText = "# Pitch Planner\n\n**MRR:** $500.00 from 100 users.\n\n- 3 signups yesterday, 1 the day before.\n- No cancellations."
}
