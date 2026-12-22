import Foundation

/// `GET /api/digests` on the Ops board: what got done on a day. `items` is the
/// Mac's daily expected-items checklist; `channels` are the rows of each
/// channel's Slack digest, without the "Needs you" line.
public struct BoardDigest: Codable, Sendable, Equatable {
    public var date: String
    public var today: String?
    public var checkedAt: String?
    public var items: [ChecklistItem]
    public var channels: [DigestChannel]
    public var errors: [String]?
    /// Today's posts, one per scheduled slot. nil on other days or when the Mac couldn't say.
    public var posts: [DayWorkItem]?
    /// Today's client blog articles, one per site.
    public var blogs: [DayWorkItem]?

    enum CodingKeys: String, CodingKey {
        case date, today, items, channels, errors, posts, blogs
        case checkedAt = "checked_at"
    }

    public init(date: String, today: String? = nil, checkedAt: String? = nil, items: [ChecklistItem], channels: [DigestChannel],
                errors: [String]? = nil, posts: [DayWorkItem]? = nil, blogs: [DayWorkItem]? = nil) {
        self.date = date
        self.today = today
        self.checkedAt = checkedAt
        self.items = items
        self.channels = channels
        self.errors = errors
        self.posts = posts
        self.blogs = blogs
    }
}

/// One of today's posts or blog articles on the checklist: which brand or site, when, and where it stands in their words
/// ("Posted", "Needs your OK", "Late: not posted yet", "Ready for you to merge (PR #321)").
public struct DayWorkItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var brand: String
    /// "08:00" (24-hour, Central), or nil for a blog with no set time.
    public var time: String?
    public var state: ChecklistItem.State
    public var detail: String

    public init(id: String, brand: String, time: String? = nil, state: ChecklistItem.State, detail: String) {
        self.id = id
        self.brand = brand
        self.time = time
        self.state = state
        self.detail = detail
    }

    /// "WhiteBoston", "Pitch Planner", "Site A".
    public var name: String { BoardFeedRules.brandName(brand) }

    /// Late because it waits for their own OK: that is a tap on the Feed, not a job for Tech.
    public var waitsForHer: Bool { state == .missed && detail.hasSuffix("needs your OK") }

    /// "8:00 AM", or nil.
    public var timeLabel: String? {
        guard let time, time.count == 5, let hour = Int(time.prefix(2)), let minute = Int(time.suffix(2)) else { return nil }
        return String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, minute, hour < 12 ? "AM" : "PM")
    }
}

public struct ChecklistItem: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable {
        case checked, missed, pending, unconfirmed
    }

    public var id: String
    public var what: String
    public var agent: String
    public var state: State
    public var detail: String

    public init(id: String, what: String, agent: String, state: State, detail: String = "") {
        self.id = id
        self.what = what
        self.agent = agent
        self.state = state
        self.detail = detail
    }
}

public struct DigestChannel: Codable, Sendable, Equatable {
    public var channel: String
    public var agent: String
    public var rows: [DigestRow]

    public init(channel: String, agent: String, rows: [DigestRow]) {
        self.channel = channel
        self.agent = agent
        self.rows = rows
    }
}

public struct DigestRow: Codable, Sendable, Equatable, Hashable {
    public var label: String
    public var value: String
    public var warn: Bool

    public init(label: String, value: String, warn: Bool = false) {
        self.label = label
        self.value = value
        self.warn = warn
    }
}

/// One agent's bubble for a day.
public struct AgentDayDigest: Sendable, Equatable, Identifiable {
    public let agentId: String
    /// What got done, in numbers ("Sent: 40 (30 new · 10 follow-ups)").
    public let doneRows: [DigestRow]
    public let checked: [ChecklistItem]
    public let missed: [ChecklistItem]
    /// Due later today.
    public let pending: [ChecklistItem]

    public var id: String { agentId }
    public var allGood: Bool { missed.isEmpty && !doneRows.contains(where: \.warn) }
}

public struct DayTotals: Sendable, Equatable {
    public let done: Int
    public let missed: Int
    public let pending: Int

    /// Everything due today so far or later: done + missed + not due yet.
    public var due: Int { done + missed + pending }
}

/// The Digest is "what got done today", green checks when
/// all is good; anything that needs them lives on the Feed instead.
public enum DayDigestPresentation {
    /// Digest rows that are status or asks, not done work: left out, unless they warn.
    public static let statusLabels: Set<String> = ["Waiting", "Blocked", "Next due", "Stuck", "Queue", "Held", "Issues"]

    /// A day's missed checks, in checklist order.
    public static func totalsMissed(_ digest: BoardDigest) -> [ChecklistItem] {
        digest.items.filter { $0.state == .missed }
    }

    /// The checklist, today's posts and today's blogs together.
    public static func totals(_ digest: BoardDigest) -> DayTotals {
        let work = (digest.posts ?? []) + (digest.blogs ?? [])
        return DayTotals(
            done: digest.items.filter { $0.state == .checked }.count + work.filter { $0.state == .checked }.count,
            missed: digest.items.filter { $0.state == .missed }.count + work.filter { $0.state == .missed }.count,
            pending: digest.items.filter { $0.state == .pending }.count + work.filter { $0.state == .pending }.count
        )
    }

    /// One bubble per agent with anything to show; agents with a miss first,
    /// then the usual agent order. Unconfirmed checks are left out (the Mac
    /// never alerts on them either).
    public static func agents(_ digest: BoardDigest) -> [AgentDayDigest] {
        var rowsByAgent: [String: [DigestRow]] = [:]
        for channel in digest.channels {
            rowsByAgent[channel.agent, default: []] += channel.rows.filter { $0.warn || !statusLabels.contains($0.label) }
        }
        let agentIds = Set(rowsByAgent.filter { !$0.value.isEmpty }.keys)
            .union(digest.items.filter { $0.state != .unconfirmed }.map(\.agent))
        let bubbles = agentIds.map { agent in
            let items = digest.items.filter { $0.agent == agent }
            return AgentDayDigest(
                agentId: agent,
                doneRows: rowsByAgent[agent] ?? [],
                checked: items.filter { $0.state == .checked },
                missed: items.filter { $0.state == .missed },
                pending: items.filter { $0.state == .pending }
            )
        }
        return bubbles.sorted {
            // Misses first, then warnings, then all good.
            let rank = { (day: AgentDayDigest) in day.missed.isEmpty ? (day.allGood ? 2 : 1) : 0 }
            if rank($0) != rank($1) { return rank($0) < rank($1) }
            return AgentCatalog.sortKey(for: $0.agentId) < AgentCatalog.sortKey(for: $1.agentId)
        }
    }

    /// A warning Tech can do nothing about: people waiting for them, or a lead list running low.
    public static let notForTech: Set<String> = ["Queue", "Customers", "Waiting", "Next due"]

    /// The message for anything else in red or orange on the Digest: a late post or blog, or a warning row.
    public static func techMessage(problem: String, detail: String, date: String) -> String {
        "From my Digest, \(date): \(problem)" + (detail.isEmpty ? "" : "\nDetail: \(detail)")
            + "\nPlease find out why, fix it if you can, and tell me what you changed. Don't post, send or publish anything twice."
    }

    /// The message the Digest sends to Tech for a missed check.
    public static func techMessage(for item: ChecklistItem, date: String) -> String {
        var lines = [
            "From my Digest: \(AgentCatalog.displayName(for: item.agent))'s daily check \"\(item.what)\" was missed on \(date).",
        ]
        if !item.detail.isEmpty { lines.append("Detail: \(item.detail)") }
        lines.append("Check id: \(item.id) (expected items)")
        lines.append("Please find out why, fix it if you can, and tell me what you changed.")
        return lines.joined(separator: "\n")
    }

    /// One message to Tech for several missed checks (a day's, or the week's),
    /// oldest day first. `days` pairs a day's label ("Mon Dec 14") with its date
    /// and misses; days without misses are left out.
    public static func techMessage(forMisses days: [(label: String, date: String, missed: [ChecklistItem])]) -> String {
        let withMisses = days.filter { !$0.missed.isEmpty }.sorted { $0.date < $1.date }
        let total = withMisses.reduce(0) { $0 + $1.missed.count }
        let span = withMisses.count == 1 ? "on \(withMisses[0].label)" : "between \(withMisses.first?.label ?? "") and \(withMisses.last?.label ?? "")"
        var lines = ["From my Digest: \(total) daily check\(total == 1 ? " was" : "s were") missed \(span)."]
        for day in withMisses {
            lines.append("")
            lines.append("\(day.label) (\(day.date)):")
            for item in day.missed {
                var line = "- \(AgentCatalog.displayName(for: item.agent)): \(item.what) (check `\(item.id)`)"
                if !item.detail.isEmpty { line += ": \(item.detail)" }
                lines.append(line)
            }
        }
        lines.append("")
        lines.append("These are expected items. Please review each one: find out why it was missed, fix what is still broken, and tell me what you changed. If one already recovered on its own, just say so.")
        return lines.joined(separator: "\n")
    }

    /// Monday through `today` as `yyyy-MM-dd`, newest first.
    public static func weekDates(today: Date = Date(), calendar: Calendar = .current) -> [String] {
        let start = DigestPeriod.week.start(now: today, calendar: calendar)
        var dates: [String] = []
        var day = calendar.startOfDay(for: today)
        while day >= start {
            dates.append(dayString(day, calendar: calendar))
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return dates
    }

    public static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
