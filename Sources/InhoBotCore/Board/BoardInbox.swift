import Foundation

/// `GET /api/inbox` on the Ops board: what waits on Jamie's reply. Emails,
/// contact forms and notices from the board's Inbox lane, plus open social
/// comments and DMs, each with the draft its Slack post shows now.
public struct BoardInbox: Codable, Sendable, Equatable {
    public var observedAt: String?
    public var messages: [InboxMessage]
    public var social: [SocialItem]

    enum CodingKeys: String, CodingKey {
        case messages, social
        case observedAt = "observed_at"
    }

    public init(observedAt: String? = nil, messages: [InboxMessage], social: [SocialItem]) {
        self.observedAt = observedAt
        self.messages = messages
        self.social = social
    }
}

public struct InboxMessage: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// message, notice or alert.
    public var kind: String
    /// Where it came in: agentmail (email), leads (website form), nbtx, pp-health, ...
    public var door: String
    public var label: String
    public var type: String
    public var fromName: String
    public var fromEmail: String
    public var subject: String
    public var text: String
    public var site: String
    public var receivedAt: String
    public var summary: String
    public var why: String
    /// The draft reply the Slack post shows now ("" when none).
    public var draft: String
    public var canReply: Bool
    /// Emails in an AgentMail inbox can be marked spam or moved to trash.
    public var canSpam: Bool
    /// The send code from its draft post: only with the owner's board sign-in.
    public var code: String?
    /// Their last Send could not be done, with the agent's reason.
    public var notSent: String?
    /// The emails before this one, oldest first.
    public var thread: [InboxThreadEntry]?
    /// What the sender puts at the end of the email ("" for the in-app chat; one ending for every email).
    public var ending: String?
    /// Someone wrote through NBTX Guide and the board has no reply button for it (the contact form). It still waits on them.
    public var person: Bool?

    enum CodingKeys: String, CodingKey {
        case id, kind, door, label, type, subject, text, site, summary, why, draft, code, thread, ending, person
        case fromName = "from_name", fromEmail = "from_email", receivedAt = "received_at"
        case canReply = "can_reply", canSpam = "can_spam", notSent = "not_sent"
    }

    public init(id: String, kind: String = "message", door: String = "agentmail", label: String = "", type: String = "",
                fromName: String = "", fromEmail: String = "", subject: String = "", text: String = "", site: String = "",
                receivedAt: String = "", summary: String = "", why: String = "", draft: String = "", canReply: Bool = true,
                canSpam: Bool = false, code: String? = nil, notSent: String? = nil, thread: [InboxThreadEntry]? = nil,
                ending: String? = nil, person: Bool? = nil) {
        self.id = id; self.kind = kind; self.door = door; self.label = label; self.type = type
        self.fromName = fromName; self.fromEmail = fromEmail; self.subject = subject; self.text = text; self.site = site
        self.receivedAt = receivedAt; self.summary = summary; self.why = why; self.draft = draft; self.canReply = canReply
        self.canSpam = canSpam; self.code = code; self.notSent = notSent; self.thread = thread; self.ending = ending; self.person = person
    }

    /// Pitch Planner's in-app support chat (replies go back into the chat;
    /// its support emails arrive as `support.email.received`).
    public var isLiveChat: Bool {
        door == "pp-support" && (type == "support.message.created" || type == "support.backfill.conversation")
    }
}

/// One earlier message of an email thread, as the board saved it: ours ("us"),
/// theirs ("them"), or the earlier emails as quoted at the bottom of their
/// reply ("quoted") when no saved copy of the thread exists.
public struct InboxThreadEntry: Codable, Sendable, Equatable, Hashable {
    public var who: String
    public var at: String
    public var subject: String
    public var text: String

    public init(who: String, at: String = "", subject: String = "", text: String) {
        self.who = who; self.at = at; self.subject = subject; self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        who = (try? c.decode(String.self, forKey: .who)) ?? "them"
        at = (try? c.decodeIfPresent(String.self, forKey: .at)) ?? ""
        subject = (try? c.decodeIfPresent(String.self, forKey: .subject)) ?? ""
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
    }

    public var isOurs: Bool { who == "us" }
    public var isQuoted: Bool { who == "quoted" }
    public var date: Date? { BoardDates.parse(at) }
}

public struct SocialItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// comment or dm.
    public var kind: String
    public var platform: String
    public var brand: String
    public var author: String
    public var text: String
    public var receivedAt: String
    public var draft: String
    public var code: String?
    public var notSent: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, platform, brand, author, text, draft, code
        case receivedAt = "received_at", notSent = "not_sent"
    }

    public init(id: String, kind: String = "comment", platform: String = "instagram", brand: String = "", author: String = "",
                text: String = "", receivedAt: String = "", draft: String = "", code: String? = nil, notSent: String? = nil) {
        self.id = id; self.kind = kind; self.platform = platform; self.brand = brand; self.author = author
        self.text = text; self.receivedAt = receivedAt; self.draft = draft; self.code = code; self.notSent = notSent
    }
}

/// One row of the Inbox tab: an email/form/notice or a social comment/DM.
public enum InboxEntry: Sendable, Equatable, Identifiable {
    case message(InboxMessage)
    case social(SocialItem)

    public var id: String {
        switch self {
        case .message(let m): return "inbox|" + m.id
        case .social(let s): return "social|" + s.id
        }
    }

    /// The board's park key (its own Skip/Done) is the same as `id`.
    public var parkKey: String { id }

    public var who: String {
        switch self {
        case .message(let m):
            let name = m.fromName.trimmingCharacters(in: .whitespaces)
            return !name.isEmpty ? name : (!m.fromEmail.isEmpty ? m.fromEmail : m.label)
        case .social(let s): return s.author.isEmpty ? "Someone" : s.author
        }
    }

    public var title: String {
        switch self {
        case .message(let m):
            if !m.subject.isEmpty { return m.subject }
            return Self.firstLine(m.text)
        case .social(let s): return Self.firstLine(s.text)
        }
    }

    /// "Email · Support inbox", "Instagram DM · Touches", ...
    public var source: String {
        switch self {
        case .message(let m):
            let what: String
            switch (m.kind, m.door) {
            case ("message", "agentmail"): what = "Email"
            case ("message", "pp-support"): what = m.isLiveChat ? "Live chat" : "Email"
            case ("message", "nbtx-chat"): what = "Chat"
            case ("message", _): what = "Form"
            case ("notice", _): what = "Notice"
            case ("alert", _):
                switch m.type {
                case "health.sentry.alert": what = "Sentry error"
                case "health.supabase.daily": what = "Daily health check"
                default: what = "Alert"
                }
            default: what = m.kind.capitalized
            }
            let place = !m.site.isEmpty ? m.site : m.label
            return place.isEmpty ? what : "\(what) · \(place)"
        case .social(let s):
            let platform = s.platform == "unknown" || s.platform.isEmpty ? "Social" : s.platform.capitalized
            let what = "\(platform) \(s.kind == "dm" ? "DM" : "comment")"
            return s.brand.isEmpty ? what : "\(what) · \(s.brand)"
        }
    }

    public var symbolName: String {
        switch self {
        case .message(let m):
            switch (m.kind, m.door) {
            case ("message", "agentmail"): return "envelope"
            case ("message", "pp-support"): return m.isLiveChat ? "bubble.left.and.bubble.right" : "envelope"
            case ("message", "nbtx-chat"): return "bubble.left.and.bubble.right"
            case ("message", _): return "doc.text"
            case ("alert", _): return "exclamationmark.triangle"
            default: return "bell"
            }
        case .social(let s): return s.kind == "dm" ? "paperplane" : "bubble.left"
        }
    }

    public var body: String {
        switch self {
        case .message(let m): return m.text
        case .social(let s): return s.text
        }
    }

    /// The emails before this one, oldest first (empty for forms, notices and DMs).
    public var thread: [InboxThreadEntry] {
        if case .message(let m) = self { return (m.thread ?? []).filter { !$0.text.isEmpty } }
        return []
    }

    /// The ending the sender adds to this reply, shown under the draft ("" when none: chat, DMs).
    public var ending: String {
        if case .message(let m) = self { return (m.ending ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return ""
    }

    public var draft: String {
        switch self {
        case .message(let m): return m.draft
        case .social(let s): return s.draft
        }
    }

    public var canReply: Bool {
        switch self {
        case .message(let m): return m.canReply && m.kind != "alert"
        case .social: return true
        }
    }

    /// A Pitch Planner health check or Sentry error (Errors tab, not Inbox).
    public var isAlert: Bool {
        if case .message(let m) = self { return m.kind == "alert" }
        return false
    }

    /// A public comment (not a DM): left to the board and Slack.
    public var isSocialComment: Bool {
        if case .social(let s) = self { return s.kind != "dm" }
        return false
    }

    /// What the Errors tab sends to Tech for an alert.
    public func techMessage(formatter: DateFormatter) -> String {
        guard case .message(let m) = self else { return "" }
        var lines = ["From my Errors tab: \(source)" + (receivedDate.map { ", \(formatter.string(from: $0))" } ?? "") + "."]
        if !m.subject.isEmpty { lines.append(m.subject) }
        if !m.text.isEmpty, m.text != m.subject { lines.append(m.text) }
        if !m.why.isEmpty { lines.append("Board note: \(m.why)") }
        lines.append("Ops board inbox item: \(m.id)")
        lines.append("Please find out why, fix it if you can, and tell me what you changed.")
        return lines.joined(separator: "\n")
    }

    public var code: String? {
        switch self {
        case .message(let m): return m.code
        case .social(let s): return s.code
        }
    }

    /// Spam and trash: only emails in an AgentMail inbox, with the send code
    /// (the Support agent's tools need their command with that code).
    public var canSpam: Bool {
        if case .message(let m) = self { return m.canSpam && m.code != nil }
        return false
    }

    /// A person's message with no reply button here (NBTX Guide's contact form).
    public var isFromPerson: Bool {
        if case .message(let m) = self { return m.person == true }
        return false
    }

    public var notSent: String? {
        switch self {
        case .message(let m): return m.notSent
        case .social(let s): return s.notSent
        }
    }

    public var receivedAt: String {
        switch self {
        case .message(let m): return m.receivedAt
        case .social(let s): return s.receivedAt
        }
    }

    public var receivedDate: Date? { BoardDates.parse(receivedAt) }

    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 120 ? String(line.prefix(117)) + "…" : line
    }
}

public extension BoardInbox {
    /// Messages and social items together, newest first.
    var entries: [InboxEntry] {
        (messages.map(InboxEntry.message) + social.map(InboxEntry.social))
            .sorted { ($0.receivedDate ?? .distantPast) > ($1.receivedDate ?? .distantPast) }
    }

    /// The Inbox tab: what Jamie replies to, and every message a person sent through NBTX Guide. Notices from no one
    /// (NBTX business submissions, new accounts) stay on the board, and so do social comments: DMs only.
    var replyEntries: [InboxEntry] { entries.filter { ($0.canReply || $0.isFromPerson) && !$0.isSocialComment } }

    /// Pitch Planner health checks and Sentry errors: the Errors tab.
    var alerts: [InboxEntry] { entries.filter(\.isAlert) }
}

/// What the Inbox sends to the Support agent: exactly the one-line commands
/// Jamie types in Slack, so Support's tools accept them as theirs.
public enum InboxCommand: String, Sendable, CaseIterable {
    case close, spam, trash

    /// "close K7Q2MX", "spam K7Q2MX", "trash K7Q2MX"; a social card closes
    /// with "skip SABCDE". nil without a code.
    public func text(for entry: InboxEntry) -> String? {
        guard let code = entry.code, !code.isEmpty else { return nil }
        switch (self, entry) {
        case (.close, .social): return "skip \(code)"
        case (.close, .message): return "close \(code)"
        case (.spam, .message): return "spam \(code)"
        case (.trash, .message): return "trash \(code)"
        default: return nil
        }
    }

    /// Their change request for the draft. Support saves the new draft, which
    /// the board (and so this app) then shows.
    public static func changeRequest(for entry: InboxEntry, note: String) -> String {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSocial: Bool
        if case .social = entry { isSocial = true } else { isSocial = false }
        let what = isSocial ? "suggested reply" : "draft reply"
        if let code = entry.code, !code.isEmpty {
            return "Change the \(what) for \(code): \(note)"
        }
        switch entry {
        case .message(let m):
            let about = m.subject.isEmpty ? "" : " about \"\(m.subject)\""
            return "Change the \(what) to \(entry.who)\(about) (board inbox item \(m.id)): \(note)"
        case .social(let s):
            return "Change the \(what) to \(entry.who)'s \(s.kind == "dm" ? "DM" : "comment") (social draft \(s.id)): \(note)"
        }
    }
}

public enum BoardDates {
    public static func parse(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = full.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
