import Foundation

/// Every send-back (a `changes` decision) and every message the owner wrote on a post (a card `nudge`), with the agent's
/// answer, read from the board's own records.
public struct ChangeRequest: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable { case sendBack, message }

    public enum Status: String, Sendable, Equatable, CaseIterable {
        case waiting, working, done, notDone, replaced, cancelled

        public var label: String {
            switch self {
            case .waiting: "Waiting"
            case .working: "Being made"
            case .done: "Done"
            case .notDone: "Couldn't do it"
            case .replaced: "Replaced"
            case .cancelled: "Cancelled"
            }
        }

        /// Still on the agent's plate.
        public var isOpen: Bool { self == .waiting || self == .working }
    }

    public let id: String
    /// The post's slot (the board card id). A slot keeps its id across versions.
    public let slot: String
    public let kind: Kind
    /// The post it was about, as the board named it then (the item), or empty.
    public let item: String
    public let brand: String
    public let text: String
    public let askedAt: Date
    public let status: Status
    /// The agent's answer (`outcome.detail`), or empty.
    public let reply: String
    public let repliedAt: Date?
    /// Who answered ("content", "qa", …), or empty.
    public let by: String
    /// The version of the post the owner asked about (the board's version id), or empty.
    public let version: String

    /// The switch puts these words first, which tells the agents the note is a standing rule for future posts, not
    /// just this one.
    public static let rulePrefix = "From now on, for all future posts (not just this one): "

    public static func note(_ text: String, rule: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return rule && !trimmed.isEmpty ? rulePrefix + trimmed : trimmed
    }

    public var isRule: Bool { text.hasPrefix(Self.rulePrefix) }
    /// Their words without the rule's lead-in.
    public var shownText: String { isRule ? String(text.dropFirst(Self.rulePrefix.count)) : text }

    public init(id: String, slot: String, kind: Kind, item: String, brand: String, text: String, askedAt: Date,
                status: Status, reply: String = "", repliedAt: Date? = nil, by: String = "", version: String = "") {
        self.id = id
        self.slot = slot
        self.kind = kind
        self.item = item
        self.brand = brand
        self.text = text
        self.askedAt = askedAt
        self.status = status
        self.reply = reply
        self.repliedAt = repliedAt
        self.by = by
        self.version = version
    }

    /// The agent's name for the answer line ("Content", "QA").
    public var agentName: String {
        let id = by.lowercased().replacingOccurrences(of: #"^agent:([a-z0-9-]+).*$"#, with: "$1", options: .regularExpression)
        switch id {
        case "": return "The agent"
        case "qa": return "QA"
        default: return id.prefix(1).uppercased() + id.dropFirst()
        }
    }
}

/// One post and everything the owner asked on it, newest first.
public struct ChangePost: Sendable, Equatable, Identifiable {
    public let slot: String
    public let title: String
    public let version: String
    public let brand: String
    public let requests: [ChangeRequest]

    public var id: String { slot }
    public var latest: Date { requests.map(\.askedAt).max() ?? .distantPast }
    public var openCount: Int { requests.filter(\.status.isOpen).count }
}

public enum ChangeRequests {
    /// All their send-backs and post messages, newest first.
    public static func all(_ board: BoardSnapshot) -> [ChangeRequest] {
        let cards = Dictionary(board.cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var list: [ChangeRequest] = []
        for decision in board.decisions where decision.str("choice") == "changes" && own(decision) {
            let slot = decision.str("id")
            guard !slot.isEmpty else { continue }
            let snapshot = decision["snapshot"]
            let outcome = decision["outcome"]
            let note = decision.str("note").trimmingCharacters(in: .whitespacesAndNewlines)
            list.append(ChangeRequest(
                id: receiptOr(decision),
                slot: slot, kind: .sendBack,
                item: snapshot?.str("item") ?? "",
                brand: brand(snapshot?.str("brand") ?? "", snapshot?.str("site") ?? "", slot: slot, card: cards[slot]),
                text: note.isEmpty ? "Sent back (no note)" : note,
                askedAt: BoardFeedRules.time(decision.str("recorded_at")) ?? .distantPast,
                status: sendBackStatus(outcome?.str("status") ?? ""),
                reply: detail(outcome),
                repliedAt: outcome.flatMap { BoardFeedRules.time($0.str("at")) },
                by: outcome?.str("by") ?? "",
                version: decision.str("version")))
        }
        for request in BoardFeedRules.ownNudges(board) {
            let slot = request.str("card")
            let note = request.str("note").trimmingCharacters(in: .whitespacesAndNewlines)
            // Taps on an ask (A/B/C, credits) and inbox, social or PR answers aren't change requests.
            guard !slot.isEmpty, !note.isEmpty, !request["answer"].truthy, !request["spend"].truthy,
                  !request["authorize"].truthy, !request["inbox"].truthy, !request["social"].truthy,
                  !request["work"].truthy else { continue }
            let outcome = request["outcome"]
            let card = cards[slot]
            list.append(ChangeRequest(
                id: receiptOr(request),
                slot: slot, kind: .message,
                item: card?.item ?? "",
                brand: brand("", "", slot: slot, card: card),
                text: note,
                askedAt: BoardFeedRules.time(request.str("recorded_at")) ?? .distantPast,
                status: messageStatus(outcome?.str("status") ?? "", cancelled: request["cancelled_by"].truthy),
                reply: detail(outcome),
                repliedAt: outcome.flatMap { BoardFeedRules.time($0.str("at")) },
                by: outcome?.str("by") ?? "",
                version: request.str("version")))
        }
        return list.sorted { $0.askedAt != $1.askedAt ? $0.askedAt > $1.askedAt : $0.id < $1.id }
    }

    /// Grouped by post, the post with the newest ask first.
    public static func posts(_ requests: [ChangeRequest], board: BoardSnapshot?) -> [ChangePost] {
        let cards = Dictionary((board?.cards ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [String] = []
        var groups: [String: [ChangeRequest]] = [:]
        for request in requests {
            if groups[request.slot] == nil { order.append(request.slot) }
            groups[request.slot, default: []].append(request)
        }
        return order.map { slot in
            let list = groups[slot] ?? []
            let item = cards[slot]?.item.isEmpty == false ? cards[slot]!.item : (list.first { !$0.item.isEmpty }?.item ?? "")
            let named = cards[slot].map(BoardFeedRules.title) ?? itemTitle(item)
            return ChangePost(slot: slot, title: named.title, version: named.version,
                              brand: list.first?.brand ?? "", requests: list)
        }
        .sorted { $0.latest > $1.latest }
    }

    /// One post's asks, oldest first, for its chat.
    public static func thread(_ slot: String, in requests: [ChangeRequest]) -> [ChangeRequest] {
        requests.filter { $0.slot == slot }.sorted { $0.askedAt < $1.askedAt }
    }

    /// How the version on screen stands against their last ask on the post.
    public enum VersionNote: Equatable, Sendable {
        /// Made after their last ask (a different version than the one the owner asked about).
        case newSinceAsk(Date)
        /// The same version the owner asked to change; the new one isn't here yet (`open`) or the agent answered without
        /// a new version.
        case sameAsAsked(Date, open: Bool)
    }

    public static func versionNote(_ card: BoardCard, in requests: [ChangeRequest]) -> VersionNote? {
        guard let last = thread(card.id, in: requests).last(where: { $0.status != .cancelled && !$0.version.isEmpty }),
              !card.version.isEmpty else { return nil }
        return last.version == card.version ? .sameAsAsked(last.askedAt, open: last.status.isOpen) : .newSinceAsk(last.askedAt)
    }

    /// A post title from an item name alone ("Open slot" when empty).
    public static func itemTitle(_ item: String) -> (title: String, version: String) {
        BoardFeedRules.title(BoardCard(.object(["kind": .string("content"), "item": .string(item)])))
    }

    static func own(_ decision: JSONValue) -> Bool {
        decision["owner"]?.boolValue != false && decision["verified"]?.boolValue != false
    }

    static func receiptOr(_ record: JSONValue) -> String {
        let receipt = record.str("receipt")
        if !receipt.isEmpty { return receipt }
        let rid = record.str("request_id")
        return rid.isEmpty ? record.str("id") + "|" + record.str("recorded_at") : rid
    }

    static func detail(_ outcome: JSONValue?) -> String {
        guard let outcome, outcome["detail"]?.isNull == false else { return "" }
        return outcome.str("detail").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sendBackStatus(_ status: String) -> ChangeRequest.Status {
        switch status {
        case "applied": .done
        case "not_applied": .notDone
        case "superseded": .replaced
        case "": .waiting
        default: .working
        }
    }

    static func messageStatus(_ status: String, cancelled: Bool) -> ChangeRequest.Status {
        switch status {
        case "made": .done
        case "not_done": .notDone
        case "" where cancelled: .cancelled
        case "": .waiting
        default: cancelled ? .cancelled : .working
        }
    }

    /// The brand key: the decision's own copy, then the card's, then the slot id (`2026-12-20/nbtx-guide/12:00`
    /// or `content:touches:…`).
    static func brand(_ saved: String, _ site: String, slot: String, card: BoardCard?) -> String {
        if !saved.isEmpty { return saved }
        if !site.isEmpty { return site }
        if let card { return card.brand.isEmpty ? card.site : card.brand }
        let parts = slot.split(separator: "/").map(String.init)
        if parts.count >= 3 { return parts[1] }
        let colon = slot.split(separator: ":").map(String.init)
        return colon.count >= 2 ? colon[1] : ""
    }
}
