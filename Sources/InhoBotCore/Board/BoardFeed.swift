import Foundation

// The Feed's view of the Ops board: what waits on Jamie, with the SAME rules as the board's "Needs you" page
// (operations-dashboard/index.html: cards, actionable, ownerBlockGroups, ownerAsks, waitingOnAgent, standingDecision,
// salesPendingIn). Ported so the phone lists exactly what the board lists; every action still goes through the board's
// own endpoints, which re-check it server-side.

// MARK: - /api/board

/// One board card (`GET /api/board` → `cards[]`), read leniently.
public struct BoardCard: Sendable, Hashable, Identifiable {
    public let raw: JSONValue

    public init(_ raw: JSONValue) { self.raw = raw }

    public var id: String { raw.str("id") }
    public var kind: String { raw.str("kind") }
    public var item: String { raw.str("item") }
    public var brand: String { raw.str("brand") }
    public var site: String { raw.str("site") }
    public var date: String { raw.str("date") }
    public var run: String { raw.str("run").isEmpty ? raw.str("time") : raw.str("run") }
    public var version: String { raw.str("version") }
    public var approvalIdentity: String { raw.str("approval_identity") }
    public var caption: String { raw.str("caption") }
    public var firstComment: String { raw.str("first_comment_text") }
    public var reviewURL: String { raw.str("review_url") }
    /// When the post's files were last written (`made_at`, the phone's board read).
    public var madeAt: Date? { BoardFeedRules.time(raw.str("made_at")) }
    /// The board's own copy of the review video (`/video?item=…`), when there is one.
    public var localVideoURL: String? {
        let path = raw.str("local_video_url")
        return path.hasPrefix("/video?item=") ? path : nil
    }
    public var prURL: String { raw.str("pr_url").isEmpty ? (raw["pr"]?.str("url") ?? "") : raw.str("pr_url") }
    public var prNumber: Int? { raw["pr"]?["number"]?.int64Value.map(Int.init) }
    public var isQueueReview: Bool { raw["queue_review"].truthy }
    public var publishingLane: String { raw.str("publishing_lane") }
    public var mediaMatchesManifest: Bool? { raw["media_matches_manifest"]?.boolValue }
    public var ownerAction: JSONValue? { raw["owner_action"].flatMap { $0.isNull ? nil : $0 } }

    /// The previews the board shows (`previews`, else `preview`): `/asset?path=` paths.
    public var previews: [String] {
        if let list = raw["previews"]?.arrayValue { return list.compactMap(\.stringValue).filter { !$0.isEmpty } }
        let one = raw.str("preview")
        return one.isEmpty ? [] : [one]
    }

    public var videoCount: Int { (raw["media"]?.arrayValue ?? []).filter { $0.str("kind") == "video" }.count }

    /// Why Approve isn't offered here (the board's `approval_block`), if so.
    public var approvalBlock: String? {
        guard let block = raw["approval_block"], block.truthy else { return nil }
        return block.stringValue ?? "This item can't be approved here."
    }
}

extension JSONValue {
    func str(_ key: String) -> String { self[key]?.stringValue ?? "" }

    /// JavaScript truthiness (null, false, 0, "" and a missing value are false).
    var truthy: Bool {
        switch self {
        case .null: return false
        case .bool(let value): return value
        case .int(let value): return value != 0
        case .double(let value): return value != 0
        case .string(let value): return !value.isEmpty
        case .array, .object: return true
        }
    }
}

extension Optional where Wrapped == JSONValue {
    var truthy: Bool { self?.truthy ?? false }
}

public struct BoardSnapshot: Sendable, Equatable {
    public let cards: [BoardCard]
    public let decisions: [JSONValue]
    public let requests: [JSONValue]
    public let parked: [String: JSONValue]

    public init(json: JSONValue) {
        cards = (json["cards"]?.arrayValue ?? []).map(BoardCard.init)
        decisions = json["decisions"]?.arrayValue ?? []
        requests = json["requests"]?.arrayValue ?? []
        parked = json["parked"]?.objectValue ?? [:]
    }
}

/// A group of cards behind one owner ask ("Waiting on you").
public struct OwnerAsk: Sendable, Equatable, Identifiable {
    public struct Choice: Sendable, Equatable, Hashable {
        public let answer: String
        public let label: String
        public let detail: String
    }

    public let key: String
    public let card: BoardCard
    public let cards: [BoardCard]
    public let action: JSONValue

    public var id: String { key }
    public var kind: String { action.str("kind") }
    public var count: Int { cards.count }
    /// This card, to take into Content's chat: posts and blogs are Content's.
    public var reference: CardReference { CardReference(id: card.id, title: title, agent: "content", agentName: "Content") }
    public var brand: String { card.brand.isEmpty ? card.site : card.brand }

    /// Credits asked for, for a spend ask.
    public var credits: Int? { action["spend"]?["credits"]?.int64Value.map(Int.init) }

    /// The board's Authorize confirmation, word for word.
    public var spendConfirm: String {
        let spend = action["spend"]
        return "On \(spend?.str("what") ?? "") for \(spend?.str("for") ?? ""). This slot only. Retakes need a new OK, and you still review the final video before it posts."
    }

    /// The board's plain words (ownerCopy).
    public var title: String {
        if kind == "spend", let spend = action["spend"] {
            return "\(spend.str("for")): needs \(BoardFeedRules.formatCredits(credits ?? 0)) credits"
        }
        if let plain = action["plain"], plain.truthy { return plain.str("title") }
        return action.str("reason")
    }

    public var subtitle: String {
        if kind == "spend", let spend = action["spend"] { return "For \(spend.str("what")). Nothing is spent until you say yes." }
        if let plain = action["plain"], plain.truthy { return plain.str("why") }
        return action.str("next_action")
    }

    /// A/B/C answers (at most four), with "Skip these N slots" wording.
    public var choices: [Choice] {
        guard kind == "feedback" else { return [] }
        return (action["plain"]?["choices"]?.arrayValue ?? []).prefix(4).map { choice in
            let answer = choice.str("answer")
            if answer == "skip" && count > 1 {
                return Choice(answer: answer, label: "Skip these \(count) slots",
                              detail: "Nothing posts in those slots. Content moves on to the next ones.")
            }
            return Choice(answer: answer, label: choice.str("label"), detail: choice.str("detail"))
        }
    }

    /// When the slots are (askWhen).
    public func when(today: String) -> String {
        let dated = cards.filter { $0.date.range(of: #"^\d{4}"#, options: .regularExpression) != nil }
            .sorted { ($0.date + $0.run) < ($1.date + $1.run) }
        guard !dated.isEmpty else { return count > 1 ? "\(count) slots" : "" }
        var days: [String] = []
        for card in dated where !days.contains(card.date) { days.append(card.date) }
        if days.count > 2 {
            return "\(dated.count) slots · \(BoardFeedRules.dayLabel(days[0], today: today)) to \(BoardFeedRules.dayLabel(days[days.count - 1], today: today))"
        }
        return days.map { day in
            let times = dated.filter { $0.date == day }.map(\.run).filter { !$0.isEmpty }.joined(separator: ", ")
            return BoardFeedRules.dayLabel(day, today: today) + (times.isEmpty ? "" : " · " + times)
        }.joined(separator: " and ")
    }
}

public enum BoardFeedRules {
    // MARK: Card lists

    /// Every card the Needs page sees: no code cards, no Library library cards.
    public static func listed(_ board: BoardSnapshot) -> [BoardCard] {
        board.cards.filter { $0.kind != "code" && libraryCategory($0).isEmpty }
    }

    /// Daily reels. The web board approves them on its own Library page, which the app doesn't have, so a finished one
    /// the owner can approve belongs with the other posts (late on Today with nothing on the Feed).
    static func dailyReels(_ board: BoardSnapshot) -> [BoardCard] {
        board.cards.filter { $0.kind == "content" && libraryCategory($0) == "daily" && !$0.approvalIdentity.isEmpty }
    }

    static func libraryCategory(_ card: BoardCard) -> String {
        let raw = card.raw
        if card.brand == "sample-world" && raw.str("format") == "library-reel" { return "daily" }
        let category = raw["draft_binding"]?.str("library_kit_category") ?? ""
        let stage = raw.str("review_stage")
        if stage == "library_picker_manual_not_a_post" && ["guide", "reaction", "demo"].contains(category) { return category }
        if stage == "library_instagram_post_now" && category == "edit" { return category }
        return stage == "library_manual_delivery_not_a_post" ? "edit" : ""
    }

    static func approvalOnRecord(_ card: BoardCard) -> Bool {
        guard let approval = card.raw["approval"] else { return false }
        return approval.str("status") == "approved" || approval["approved"]?.boolValue == true
    }

    public static func contentStatus(_ card: BoardCard) -> String {
        let state = card.raw.str("state").lowercased()
        let holds = (card.raw["holds"]?.arrayValue ?? []).compactMap(\.stringValue)
        if state.contains("fail") { return "failed" }
        if state == "blocked" || !holds.isEmpty {
            return holds.contains { $0.range(of: #"\bhold\b|\bheld\b|paused"#, options: [.regularExpression, .caseInsensitive]) != nil } ? "held" : "blocked"
        }
        let destinations = (card.raw["destinations"]?.objectValue ?? [:]).values.map { $0.stringValue ?? "" }
        if !destinations.isEmpty && destinations.allSatisfy({ $0.range(of: "live-verified", options: .caseInsensitive) != nil }) { return "live" }
        if !destinations.isEmpty && destinations.allSatisfy({ $0.range(of: "published-receipt", options: .caseInsensitive) != nil }) { return "published" }
        if state.range(of: "publishing|posting|merging", options: .regularExpression) != nil { return "publishing" }
        if state == "producing" || state == "draft" { return "producing" }
        if state == "review" { return approvalOnRecord(card) ? "approved" : (card.item.isEmpty ? "unknown" : "review") }
        if state == "approved-ready" || state == "approved" { return "approved" }
        if state == "missing" { return "missing" }
        return card.raw["planned"].truthy ? "planned" : "unknown"
    }

    static func routine(_ card: BoardCard) -> Bool {
        (card.raw["pr"]?.str("branch") ?? "").range(of: "^codex/(blog|aim)/", options: .regularExpression) != nil
    }

    // MARK: Decisions and requests

    static func decisions(for card: BoardCard, in board: BoardSnapshot) -> [JSONValue] {
        board.decisions.filter { $0.str("id") == card.id }
    }

    static func isCurrent(_ decision: JSONValue) -> Bool {
        if let current = decision["current"] { return current.truthy }
        return decision["current_version"].truthy
    }

    static func isOwnerCurrent(_ decision: JSONValue) -> Bool {
        isCurrent(decision) && decision["owner"]?.boolValue != false
    }

    static func hasCurrentDecision(_ card: BoardCard, in board: BoardSnapshot) -> Bool {
        decisions(for: card, in: board).contains(where: isOwnerCurrent)
    }

    static func ownNudges(_ board: BoardSnapshot) -> [JSONValue] {
        board.requests.filter { $0["verified"].truthy && $0["owner"].truthy && $0.str("action") == "nudge" }
    }

    static func nudges(for card: BoardCard, in board: BoardSnapshot) -> [JSONValue] {
        ownNudges(board).filter { $0.str("card") == card.id }.sorted { $0.str("recorded_at") < $1.str("recorded_at") }
    }

    static func nudgeFinal(_ request: JSONValue) -> Bool {
        ["made", "not_done"].contains(request["outcome"]?.str("status") ?? "")
    }

    static func time(_ iso: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    }

    static func replyAt(_ request: JSONValue) -> Date {
        let at = request["outcome"]?.str("at") ?? ""
        return time(at.isEmpty ? request.str("recorded_at") : at) ?? .distantPast
    }

    /// A review item whose latest message from them is still open waits on the agent, not on them.
    static func waitingOnAgent(_ card: BoardCard, in board: BoardSnapshot) -> Bool {
        guard card.kind == "content" else { return false }
        let mine = nudges(for: card, in: board)
        guard let latest = mine.last(where: { !$0["cancelled_by"].truthy }) else { return false }
        if nudgeFinal(latest) || latest["answer"].truthy || latest["spend"].truthy || latest["inbox"].truthy
            || latest["social"].truthy || latest["work"].truthy { return false }
        if latest["version"].truthy && latest.str("version") != card.version { return false }
        let sent = time(latest.str("recorded_at")) ?? .distantPast
        if mine.contains(where: { nudgeFinal($0) && (time($0["outcome"]?.str("at") ?? "") ?? .distantPast) > sent }) { return false }
        return true
    }

    static func standingDecision(_ card: BoardCard, in board: BoardSnapshot) -> JSONValue? {
        decisions(for: card, in: board)
            .filter { isOwnerCurrent($0) && !$0["superseded_by"].truthy && !$0["conflict"].truthy
                && !["not_applied", "superseded"].contains($0["outcome"]?.str("status") ?? "") }
            .sorted { $0.str("recorded_at") > $1.str("recorded_at") }
            .first
    }

    // MARK: Ready for your review

    /// Content waiting for their OK, and non-routine blog PRs (the board's `actionable`).
    public static func readyForReview(_ board: BoardSnapshot) -> [BoardCard] {
        (listed(board) + dailyReels(board)).filter { card in
            if hasCurrentDecision(card, in: board) { return false }
            if card.kind == "content" {
                return !card.item.isEmpty && contentStatus(card) == "review" && !waitingOnAgent(card, in: board)
                    && (!card.isQueueReview || !card.approvalIdentity.isEmpty)
            }
            guard let pr = card.raw["pr"], pr.truthy else { return false }
            return pr.str("state") == "open" && !pr["draft"].truthy && !routine(card)
        }
    }

    /// Their earlier receipts on this item that nothing replaced yet: a new tap
    /// replaces them (the board's `decide`), so an old Reject can't keep blocking.
    public static func supersedes(_ card: BoardCard, in board: BoardSnapshot) -> [String] {
        let prOf: (JSONValue) -> String = { decision in
            let snapshot = decision["snapshot"]
            let url = snapshot?.str("pr_url") ?? ""
            return url.isEmpty ? (snapshot?["pr"]?.str("url") ?? "") : url
        }
        let thisPR = card.prURL
        return decisions(for: card, in: board)
            .filter { $0["verified"]?.boolValue != false && $0["owner"]?.boolValue != false && !$0["superseded_by"].truthy
                && $0["receipt"].truthy && (thisPR.isEmpty || prOf($0).isEmpty || prOf($0) == thisPR) }
            .sorted { $0.str("recorded_at") > $1.str("recorded_at") }
            .prefix(20)
            .map { $0.str("receipt") }
    }

    // MARK: Waiting on you

    /// Owner asks not parked, sent, decided, FYI or their own holds (the board's `ownerAsks`).
    public static func ownerAsks(_ board: BoardSnapshot, now: Date = Date()) -> [OwnerAsk] {
        var order: [String] = []
        var groups: [String: (card: BoardCard, action: JSONValue, cards: [BoardCard])] = [:]
        for card in listed(board) {
            guard let action = card.ownerAction else { continue }
            let key = askKey(card, action: action)
            if groups[key] == nil {
                order.append(key)
                groups[key] = (card, action, [])
            }
            groups[key]?.cards.append(card)
        }
        // A brand's open question also covers its later stuck slots: one card, not two.
        var folded: Set<String> = []
        for key in order {
            guard let group = groups[key], !folded.contains(key),
                  ["options", "direction", "material"].contains(group.action["plain"]?.str("type") ?? "") else { continue }
            let first = group.cards.map(\.date).sorted().first ?? ""
            for other in order where other != key && !folded.contains(other) {
                guard let o = groups[other], o.action["plain"]?.str("type") == "stalled",
                      o.card.brand == group.card.brand, o.card.date >= first else { continue }
                groups[key]?.cards.append(contentsOf: o.cards)
                folded.insert(other)
            }
        }
        let rank = ["spend": 0, "feedback": 1, "hold": 2]
        return order.filter { !folded.contains($0) }.compactMap { key -> OwnerAsk? in
            guard let group = groups[key] else { return nil }
            let ask = OwnerAsk(key: key, card: group.card, cards: group.cards, action: group.action)
            let kind = ask.kind
            if board.parked[key].truthy || ask.action["plain"]?.str("type") == "fyi" || kind == "hold" { return nil }
            let sent = kind == "spend" ? spendSent(group.card, in: board) : kind == "feedback" ? answerSent(group.cards, in: board, now: now) : false
            if sent { return nil }
            let decided = kind != "spend" && group.cards.allSatisfy { standingDecision($0, in: board) != nil }
            if decided { return nil }
            return ask
        }
        .sorted { (rank[$0.kind] ?? 1, $0.card.date) < (rank[$1.kind] ?? 1, $1.card.date) }
    }

    static func askKey(_ card: BoardCard, action: JSONValue) -> String {
        let key = action.str("key")
        return key.isEmpty ? (card.brand.isEmpty ? card.site : card.brand) + "|" + action.str("reason") : key
    }

    static func spendSent(_ card: BoardCard, in board: BoardSnapshot) -> Bool {
        guard let ask = card.ownerAction?["spend"], ask.truthy,
              let latest = nudges(for: card, in: board).filter({ $0["spend"].truthy && !$0["cancelled_by"].truthy }).last,
              latest["spend"]?["credits"] == ask["credits"],
              latest["spend"]?.str("ask") == card.ownerAction?.str("next_action") else { return false }
        return latest["outcome"]?.str("status") != "not_done"
    }

    static func answerSent(_ cards: [BoardCard], in board: BoardSnapshot, now: Date) -> Bool {
        let ids = Set(cards.map(\.id))
        let latest = ownNudges(board)
            .filter { !$0["cancelled_by"].truthy && !$0["spend"].truthy
                && (ids.contains($0.str("card")) || ($0["cards"]?.arrayValue ?? []).contains { ids.contains($0.stringValue ?? "") }) }
            .sorted { $0.str("recorded_at") < $1.str("recorded_at") }
            .last
        guard let latest, latest["outcome"]?.str("status") != "not_done" else { return false }
        return now.timeIntervalSince(replyAt(latest)) < 24 * 3600
    }

    // MARK: Words

    static let brands = ["whiteboston": "WhiteBoston", "pitch-planner": "Pitch Planner", "touches": "Touches",
                         "jl": "Jamie Lane", "nbtx-guide": "NBTX Guide", "riverside-fc": "Riverside FC",
                         "sample-world": "Sample World"]
    static let sites = ["whiteboston": "WhiteBoston", "site-a": "Site A", "site-b": "Site B", "site-c": "Site C", "site-d": "Site D",
                        "staging": "Staging", "site-e": "Site E", "nbtx": "NBTX Guide", "pitch": "Pitch Planner",
                        "agentsites": "Agent Sites", "jlane": "J. Lane"]
    static let acronyms = ["gbp": "GBP", "pp": "PP", "pov": "POV", "seo": "SEO", "faq": "FAQ", "wb": "WB", "jl": "JL",
                           "fc": "FC", "nbtx": "NBTX", "ai": "AI", "cta": "CTA", "diy": "DIY"]
    static let brandTokens: Set<String> = ["mon", "tue", "wed", "thu", "fri", "sat", "sun", "whiteboston", "wb", "touches", "jl",
                                           "pitch", "planner", "pp", "nbtx", "guide", "fc", "riverside", "sample", "world"]
    static let noise = brandTokens.union(["carousel", "video", "meme", "episode", "documentary", "reel", "fb", "ig"])

    public static func brandName(_ key: String) -> String {
        if let name = brands[key] ?? sites[key] { return name }
        let words = (key.isEmpty ? "Unknown" : key).replacingOccurrences(of: "-", with: " ")
        return words.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// The board's title for a card (`friendly`), and its version tag ("v3").
    public static func title(_ card: BoardCard) -> (title: String, version: String) {
        if card.kind == "blogs" {
            let raw = card.raw["pr"]?.str("title") ?? ""
            let text = (raw.isEmpty ? card.raw.str("title") : raw)
                .replacingOccurrences(of: #"^(Blog draft|Blog|Guide):\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            return (text.isEmpty ? brandName(card.site) + " blog" : text, "")
        }
        guard !card.item.isEmpty else { return ("Open slot", "") }
        let raw = card.item.replacingOccurrences(of: #"^\d{4}-\d{2}-\d{2}-"#, with: "", options: .regularExpression)
            .split(separator: "-").map(String.init)
        let isVersion: (String) -> Bool = { $0.range(of: #"^v\d+$"#, options: .regularExpression) != nil }
        let version = raw.filter(isVersion).last ?? mediaVersion(card)
        // Numbers are dates and times ("jl-2026-12-23-…", "nbtx-fb-20261220-1200-…"), not words of the title.
        var parts = raw.filter { !isVersion($0) && !$0.allSatisfy(\.isNumber) && !noise.contains($0) }
        if parts.isEmpty { parts = raw.filter { !isVersion($0) && !brandTokens.contains($0) } }
        let text = parts.map { acronyms[$0] ?? $0 }.joined(separator: " ")
        return (text.prefix(1).uppercased() + text.dropFirst(), version)
    }

    /// The version in the post's file names when the item name has none ("JL-2026-12-23-structure-v4.mp4" → "v4"):
    /// the highest one.
    static func mediaVersion(_ card: BoardCard) -> String {
        let numbers = (card.raw["media"]?.arrayValue ?? []).compactMap { media -> Int? in
            let name = media.str("name").lowercased()
            guard let range = name.range(of: #"(?<![a-z0-9])v(\d{1,3})(?![0-9])"#, options: .regularExpression) else { return nil }
            return Int(name[range].dropFirst())
        }
        return numbers.max().map { "v\($0)" } ?? ""
    }

    /// "Today", "Tomorrow" or "Thu Dec 18".
    public static func dayLabel(_ day: String, today: String) -> String {
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return day }
        if day == today { return "Today" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        let parts = day.split(separator: "-").compactMap { Int($0) }
        let todayParts = today.split(separator: "-").compactMap { Int($0) }
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) else { return day }
        if todayParts.count == 3,
           let todayDate = calendar.date(from: DateComponents(year: todayParts[0], month: todayParts[1], day: todayParts[2], hour: 12)),
           calendar.dateComponents([.day], from: todayDate, to: date).day == 1 { return "Tomorrow" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE MMM d"
        return formatter.string(from: date)
    }

    /// When a review card is due: "#123" for a PR, else "Today · 9:00 AM" (a queue review shows its planned slot).
    public static func when(_ card: BoardCard, today: String) -> String {
        if card.kind == "blogs" { return card.prNumber.map { "#\($0)" } ?? "" }
        let time = slotTime(card)
        return dayLabel(card.date, today: today) + (time.isEmpty ? "" : " · " + clockLabel(time))
    }

    /// The post's planned "HH:MM", or "" when it has no time yet.
    static func slotTime(_ card: BoardCard) -> String {
        let origin = card.raw.str("origin_slot").split(separator: "/").last.map(String.init) ?? ""
        return [origin, card.run].first { $0.range(of: #"^\d{2}:\d{2}$"#, options: .regularExpression) != nil } ?? ""
    }

    static func clockLabel(_ time: String) -> String {
        guard let hour = Int(time.prefix(2)), let minute = Int(time.suffix(2)) else { return time }
        return String(format: "%d:%02d %@", hour % 12 == 0 ? 12 : hour % 12, minute, hour < 12 ? "AM" : "PM")
    }

    public struct ReviewDay: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let cards: [BoardCard]
    }

    /// The review list by day: today, tomorrow, then later days, each by time of day; anything whose day has passed or
    /// that has no day comes last.
    public static func reviewDays(_ cards: [BoardCard], today: String) -> [ReviewDay] {
        let dated = { (card: BoardCard) in
            card.date.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil && card.date >= today
        }
        let time = { (card: BoardCard) in slotTime(card).isEmpty ? "99:99" : slotTime(card) }
        var days: [String: [BoardCard]] = [:]
        for card in cards { days[dated(card) ? card.date : "earlier", default: []].append(card) }
        return days.keys.sorted().map { day in            // "earlier" sorts after every date
            let sorted = days[day, default: []].sorted { ($0.date, time($0), $0.id) < ($1.date, time($1), $1.id) }
            return ReviewDay(id: day, title: day == "earlier" ? "Earlier" : dayLabel(day, today: today), cards: sorted)
        }
    }

    static func formatCredits(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

// MARK: - /api/sales

/// The Sales page's batch and warm leads (`GET /api/sales`).
public struct BoardSales: Sendable, Equatable {
    public struct Email: Sendable, Equatable, Identifiable {
        public let key: String
        public let digest: String
        public let business: String
        public let to: String
        public let subject: String
        public let step: String
        public let bodyText: String
        public var id: String { key }
    }

    public struct Lead: Sendable, Equatable, Identifiable {
        public let business: String
        public let name: String
        public let email: String
        public let campaign: String
        public let lastFromThem: String
        public let quietDays: Int?
        public let said: String
        public let nextStep: String
        public var id: String { [business, name, email].joined(separator: "|") }
        public var title: String { [business, name, email].first { !$0.isEmpty } ?? "Lead" }
    }

    public let available: Bool
    /// The Sales agent's real batch for today (`batch.source == "planner"`).
    public let isFinalBatch: Bool
    public let sendEnabled: Bool
    public let runHours: String
    /// Approval waiting: has a digest, not approved, no send status yet.
    public let pending: [Email]
    /// Approved, not sent yet (Withdraw still works).
    public let approvedWaiting: [String]
    public let leadsWaiting: [Lead]

    public init(json: JSONValue) {
        available = json["available"]?.boolValue != false
        let batch = json["batch"]
        isFinalBatch = batch?.str("source") == "planner"
        let approval = json["approval"]
        sendEnabled = approval?["send_enabled"]?.boolValue == true
        runHours = json["run_hours"]?.stringValue ?? ""
        let statuses = approval?["statuses"]?.objectValue ?? [:]
        pending = (batch?["emails"]?.arrayValue ?? []).compactMap { email in
            let key = email.str("key"), digest = email.str("digest")
            // Their template approval covers these, so never ask again.
            guard !key.isEmpty, !digest.isEmpty, !email["approved_at"].truthy, !email["template_approved"].truthy,
                  !statuses[key].truthy else { return nil }
            let subject = email.str("subject").isEmpty ? email.str("thread_subject") : email.str("subject")
            return Email(key: key, digest: digest, business: email.str("business"), to: email.str("to"), subject: subject,
                         step: email["step"].map { $0.stringValue ?? $0.int64Value.map { String($0) } ?? "" } ?? "",
                         bodyText: email["body"]?.str("text") ?? "")
        }
        approvedWaiting = (approval?["board_waiting"]?.arrayValue ?? []).map { $0.str("key") }.filter { !$0.isEmpty }
        leadsWaiting = (json["warm"]?["leads"]?.arrayValue ?? []).filter { $0["waiting_on_us"].truthy }.map { lead in
            Lead(business: lead.str("business"), name: lead.str("name"), email: lead.str("email"), campaign: lead.str("campaign"),
                 lastFromThem: lead.str("last_from_them"), quietDays: lead["quiet_days"]?.int64Value.map(Int.init),
                 said: lead.str("said"), nextStep: lead.str("next_step"))
        }
    }
}
