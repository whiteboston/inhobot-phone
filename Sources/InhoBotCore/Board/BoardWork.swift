import Foundation

/// The board's open GitHub PRs and issues (`GET /api/work`, the "PRs & issues" tab): read from GitHub by a script
/// at most every 10 minutes, each with the board's plain status. Answers go back through the board's owner request
/// (`/api/request`, `work`), and Tech (QA) applies them on GitHub.
public struct BoardWork: Sendable, Equatable {
    public struct Item: Sendable, Equatable, Hashable, Identifiable {
        public let raw: JSONValue
        public init(_ raw: JSONValue) { self.raw = raw }

        /// `work|owner/repo#12`
        public var id: String { raw.str("key") }
        public var key: String { raw.str("key") }
        public var isPR: Bool { raw.str("kind") == "pr" }
        public var repo: String { raw.str("repo") }
        public var repoName: String { repo.split(separator: "/").last.map(String.init) ?? repo }
        public var number: Int { raw["number"]?.int64Value.map(Int.init) ?? 0 }
        public var title: String { raw.str("title") }
        public var url: String { raw.str("url") }
        public var status: String { prNeedsHer ? "needs_you" : raw.str("status") }
        public var label: String { prNeedsHer ? "Needs you" : raw.str("label") }
        public var why: String {
            prNeedsHer ? "An agent needs your input or OK on this PR. Its question is in the latest PR comment on GitHub." : raw.str("why")
        }
        public var labels: [String] { (raw["labels"]?.arrayValue ?? []).compactMap(\.stringValue) }
        /// A PR an agent labeled needs-owner waits on their words, like such an issue (Tech's asks
        /// move to needs-owner PRs and issues). A merge-ready PR keeps its merge OK.
        public var prNeedsHer: Bool { isPR && raw.str("status") != "merge_ready" && labels.contains("needs-owner") }
        public var action: String { raw.str("action") }
        public var reason: String { raw.str("reason") }
        public var updatedAt: Date? { BoardFeedRules.time(raw.str("updated_at")) }
        /// What the PR changes, or what the issue asks.
        public var description: String {
            let body = raw.str("body")
            return !isPR && !body.isEmpty ? body : raw.str("summary")
        }
        public var lastComment: (text: String, at: Date?)? {
            guard let comment = raw["last_comment"], !comment.str("text").isEmpty else { return nil }
            return (comment.str("text"), BoardFeedRules.time(comment.str("at")))
        }
        public var isDraft: Bool { status == "draft" }
        public var isMergeReady: Bool { isPR && raw.str("status") == "merge_ready" }

        /// The board's `workAsk`: a merge-ready PR, a needs-owner PR, or an issue waiting on them or not queued.
        public var asksHer: Bool { isMergeReady || prNeedsHer || (!isPR && ["needs_you", "open"].contains(status)) }

        /// The item waits on their words, not a go-ahead (the board's primary button is Reply).
        public var wantsReply: Bool { prNeedsHer || (!isPR && action == "reply") }

        /// "PR #12" / "Issue #12"
        public var shortName: String { (isPR ? "PR #" : "Issue #") + String(number) }

        public static func == (a: Item, b: Item) -> Bool { a.raw == b.raw }
        public func hash(into hasher: inout Hasher) { hasher.combine(key) }
    }

    public let prs: [Item]
    public let issues: [Item]
    public let refreshedAt: Date?
    public let refreshing: Bool
    public let error: String?

    public init(json: JSONValue) {
        let data = json["data"]
        prs = (data?["prs"]?.arrayValue ?? []).map(Item.init).filter { !$0.key.isEmpty }
        issues = (data?["issues"]?.arrayValue ?? []).map(Item.init).filter { !$0.key.isEmpty }
        refreshedAt = BoardFeedRules.time(data?.str("refreshed_at") ?? "")
        refreshing = json["refreshing"].truthy
        let message = json["error"]?.stringValue ?? ""
        error = message.isEmpty ? nil : message
    }

    public var all: [Item] { prs + issues }
    /// Nothing read from GitHub yet (the board reads it in the background).
    public var isEmpty: Bool { refreshedAt == nil && all.isEmpty }
}

/// What the owner sent on one PR or issue, and how far Tech got (the board's `workAnswerState`).
public struct WorkAnswer: Sendable, Equatable {
    public enum Stage: Sendable, Equatable { case waiting, working, done, couldNot }
    public let stage: Stage
    public let answer: String?
    public let detail: String
    public let sentAt: Date?

    public init(stage: Stage, answer: String?, detail: String, sentAt: Date?) {
        self.stage = stage
        self.answer = answer
        self.detail = detail
        self.sentAt = sentAt
    }

    /// One line for the row: "Sent 5 min ago · waiting for Tech", "Tech is on it: …", "Tech: …", "Tech couldn't: …".
    public func line(now: Date = Date()) -> String {
        let prefix = ["go": "Go ahead · ", "check": "Check first · ", "skip": "Won't do · ", "merge": "OK to merge · "][answer ?? ""] ?? ""
        switch stage {
        case .waiting:
            let when = sentAt.map { $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) } ?? "just now"
            return prefix + "Sent \(when) · waiting for Tech"
        case .working: return prefix + "Tech is on it" + (detail.isEmpty ? "" : ": " + detail)
        case .done: return prefix + "Tech: " + (detail.isEmpty ? "done" : detail)
        case .couldNot: return prefix + "Tech couldn't" + (detail.isEmpty ? "" : ": " + detail)
        }
    }
}

public enum BoardWorkRules {
    /// Their latest answer on an item that wasn't taken back (any outcome), for showing its state.
    static func latestAnswer(_ item: BoardWork.Item, in board: BoardSnapshot) -> JSONValue? {
        BoardFeedRules.ownNudges(board)
            .filter { $0.str("work") == item.key && !$0["cancelled_by"].truthy }
            .sorted { $0.str("recorded_at") < $1.str("recorded_at") }
            .last
    }

    /// The board's `workSent`: an answer that is still open or done (not one Tech couldn't do).
    public static func sent(_ item: BoardWork.Item, in board: BoardSnapshot) -> Bool {
        guard let answer = latestAnswer(item, in: board) else { return false }
        return answer["outcome"]?.str("status") != "not_done"
    }

    /// The code card behind a ready PR (`kind: code`, `work_key`): their merge OK is a decision on it.
    public static func card(for item: BoardWork.Item, in board: BoardSnapshot) -> BoardCard? {
        guard item.isPR else { return nil }
        return board.cards.first { $0.kind == "code" && $0.raw.str("work_key") == item.key }
    }

    /// The board's `workDecided`: the owner already gave this exact PR version a decision.
    public static func decided(_ item: BoardWork.Item, in board: BoardSnapshot) -> Bool {
        guard let card = card(for: item, in: board) else { return false }
        return BoardFeedRules.hasCurrentDecision(card, in: board)
    }

    public static func parked(_ item: BoardWork.Item, in board: BoardSnapshot?) -> Bool {
        board?.parked[item.key] != nil
    }

    /// The board's `workNeeds`: asks them, isn't parked, and has no decision (merge-ready PR) or answer (the rest) yet.
    public static func needsHer(_ item: BoardWork.Item, in board: BoardSnapshot?) -> Bool {
        guard item.asksHer, !parked(item, in: board) else { return false }
        guard let board else { return true }
        return item.isMergeReady ? !decided(item, in: board) : !sent(item, in: board)
    }

    /// The state of their latest answer, hidden a day after Tech finished (as on the board).
    public static func answerState(_ item: BoardWork.Item, in board: BoardSnapshot?, now: Date = Date()) -> WorkAnswer? {
        guard let board, let answer = latestAnswer(item, in: board) else { return nil }
        if BoardFeedRules.nudgeFinal(answer) && now.timeIntervalSince(BoardFeedRules.replyAt(answer)) > 86_400 { return nil }
        let outcome = answer["outcome"]
        let status = outcome?.str("status") ?? ""
        let stage: WorkAnswer.Stage = status == "made" ? .done : status == "not_done" ? .couldNot : status.isEmpty ? .waiting : .working
        let reply = answer["answer"]?.stringValue
        return WorkAnswer(stage: stage, answer: reply, detail: outcome?.str("detail") ?? "",
                          sentAt: BoardFeedRules.time(answer.str("recorded_at")))
    }

    /// The board's groups: what needs them, what agents are on, drafts, and parked.
    public struct Groups: Sendable, Equatable {
        public var needsYou: [BoardWork.Item] = []
        public var waiting: [BoardWork.Item] = []
        public var working: [BoardWork.Item] = []
        public var drafts: [BoardWork.Item] = []
        public var parked: [BoardWork.Item] = []
        public init() {}
    }

    public static func groups(_ work: BoardWork, board: BoardSnapshot?) -> Groups {
        var groups = Groups()
        let newest: (BoardWork.Item, BoardWork.Item) -> Bool = { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        // PRs first, then issues the watcher gave up on, then other asks, then issues nobody queued (the board's rank).
        let rank: (BoardWork.Item) -> Int = { $0.isPR ? 0 : $0.status == "open" ? 3 : $0.action == "retry" ? 1 : 2 }
        for item in work.all {
            if parked(item, in: board) { groups.parked.append(item) }
            else if item.asksHer { needsHer(item, in: board) ? groups.needsYou.append(item) : groups.waiting.append(item) }
            else if item.isDraft { groups.drafts.append(item) }
            else { groups.working.append(item) }
        }
        groups.needsYou.sort { rank($0) != rank($1) ? rank($0) < rank($1) : newest($0, $1) }
        groups.waiting.sort(by: newest)
        groups.working.sort { $0.isPR != $1.isPR ? $0.isPR : newest($0, $1) }
        groups.drafts.sort(by: newest)
        groups.parked.sort(by: newest)
        return groups
    }

    /// Their one-swipe "Send to Tech" on a PR.
    public static let unblockNote = "Please review this PR and unblock it: bring it up to date with main, fix failing checks or "
        + "requested changes, and get the Claude and Codex reviews done so it reaches Ready to merge. If something needs my "
        + "decision, tell me exactly what."
}
