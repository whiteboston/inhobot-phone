import Foundation

/// The board's Claude account routing (`GET /api/claude-routing`): which signed-in Claude account runs new jobs in
/// each lane, the Content backup, and each account's usage. A change affects new jobs only; running and saved
/// sessions keep their account. Reading it never launches anything.
public struct ClaudeRouting: Decodable, Sendable, Equatable {
    public struct Route: Decodable, Sendable, Equatable {
        public let role: String
        public let choice: String?
        public let email: String?

        /// The account id this route uses (the board's `accountFor`): `primary` is the lane's own account and
        /// `backup2` is the PR account.
        public var accountId: String? {
            switch choice {
            case nil: return nil
            case "primary": return role
            case "backup2": return "pr"
            default: return choice
            }
        }
    }

    public struct Window: Decodable, Sendable, Equatable, Identifiable {
        public let id: String?
        public let title: String?
        public let used: Double?
        public let resetsAt: String?
        public let resetLabel: String?

        enum CodingKeys: String, CodingKey {
            case id, title, used
            case resetsAt = "resets_at"
            case resetLabel = "reset_label"
        }

        public var percent: Int { Int(max(0, min(100, used ?? 0)).rounded()) }
        public var resetDate: Date? { resetsAt.flatMap(ClaudeRouting.date) }
    }

    public struct Risk: Decodable, Sendable, Equatable {
        public let level: String?
        public let label: String?
        public let windowId: String?
        public let reason: String?

        enum CodingKeys: String, CodingKey {
            case level, label, reason
            case windowId = "window_id"
        }

        /// Yellow or red: the board shows the reason.
        public var isWarning: Bool { level == "yellow" || level == "red" }
    }

    public struct Account: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let email: String
        public let status: String?
        public let stale: Bool?
        public let windows: [Window]
        public let risk: Risk?

        enum CodingKeys: String, CodingKey { case id, email, status, stale, windows, risk }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            email = try c.decodeIfPresent(String.self, forKey: .email) ?? id
            status = try c.decodeIfPresent(String.self, forKey: .status)
            stale = try c.decodeIfPresent(Bool.self, forKey: .stale)
            windows = try c.decodeIfPresent([Window].self, forKey: .windows) ?? []
            risk = try c.decodeIfPresent(Risk.self, forKey: .risk)
        }

        public var signedIn: Bool { status == "signed_in" }

        /// The weekly window that resets next (the board sorts by it): "Weekly · all models" first.
        public var weeklyReset: Date? {
            let weekly = windows.first { ($0.title ?? "").range(of: #"^weekly\b.*all models"#, options: [.regularExpression, .caseInsensitive]) != nil }
                ?? windows.first { ($0.title ?? "").lowercased().hasPrefix("weekly") }
            return weekly?.resetDate
        }
    }

    /// Which Claude login the OpenClaw bots use: account A or account B. Switching restarts the gateway once the bots
    /// are idle. Missing on an older board; `error` when the board can't read OpenClaw's config.
    public struct OpenClaw: Decodable, Sendable, Equatable {
        public struct Choice: Decodable, Sendable, Equatable, Identifiable {
            public let id: String
            public let email: String
        }

        public let account: String?
        public let email: String?
        public let choices: [Choice]
        public let error: String?

        enum CodingKeys: String, CodingKey { case account, email, choices, error }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            account = try c.decodeIfPresent(String.self, forKey: .account)
            email = try c.decodeIfPresent(String.self, forKey: .email)
            choices = try c.decodeIfPresent([Choice].self, forKey: .choices) ?? []
            error = try c.decodeIfPresent(String.self, forKey: .error)
        }
    }

    public let roles: [String: Route]
    public let contentBackup: Route?
    public let accounts: [Account]
    public let checkedAt: String?
    public let openclaw: OpenClaw?

    enum CodingKeys: String, CodingKey {
        case roles, accounts, openclaw
        case contentBackup = "content_backup"
        case checkedAt = "checked_at"
    }

    /// The lanes in the board's order, with its names.
    public static let lanes: [(role: String, name: String, hint: String)] = [
        ("content", "Content jobs", "Social posts, videos and carousels"),
        ("blog", "Blog jobs", "Blog routines and their reviewers"),
        ("pr", "PR review jobs", "Pull request reviews and merges"),
    ]

    public var checkedDate: Date? { checkedAt.flatMap(Self.date) }

    /// Soonest weekly reset first (that account gets fresh weekly usage next), as on the board.
    public var accountsByReset: [Account] {
        accounts.enumerated().sorted { a, b in
            switch (a.element.weeklyReset, b.element.weeklyReset) {
            case let (x?, y?): return x == y ? a.offset < b.offset : x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// The lane names an account runs now ("content jobs, PR review jobs").
    public func lanes(using accountId: String) -> [String] {
        Self.lanes.filter { roles[$0.role]?.accountId == accountId }.map(\.name)
    }

    static func date(_ iso: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }
}
