import Foundation

/// Unread replies in the app's agent chats. Kept on the phone only: for each chat, the time of the newest agent reply
/// the owner has seen, plus the chats the owner marked unread themself. Nothing here talks to the Gateway.
public struct ChatReadState: Codable, Equatable, Sendable {
    /// Session key -> the newest agent reply the owner has seen in that chat.
    public var lastRead: [String: Date]
    /// Chats the owner marked unread ("Mark as unread"); cleared when the owner opens the chat or marks it read.
    public var markedUnread: Set<String>

    public init(lastRead: [String: Date] = [:], markedUnread: Set<String> = []) {
        self.lastRead = lastRead
        self.markedUnread = markedUnread
    }

    /// The newest finished agent reply's time in `messages` (messages without a time, and replies still being
    /// written, are skipped: a reply counts once, when it is done).
    public static func latestReply(in messages: [ChatMessage]) -> Date? {
        messages.lazy.filter { $0.role == .assistant && !$0.inProgress }.compactMap(\.timestamp).max()
    }

    /// Agent replies newer than the last one the owner saw in this chat. The first time a chat is seen at all, everything
    /// already there counts as read (no flood of old replies on a new install).
    public mutating func newReplies(in messages: [ChatMessage], sessionKey: String) -> Int {
        guard let seen = lastRead[sessionKey] else {
            lastRead[sessionKey] = Self.latestReply(in: messages) ?? .distantPast
            return 0
        }
        return messages.filter { $0.role == .assistant && !$0.inProgress && ($0.timestamp.map { $0 > seen } ?? false) }.count
    }

    /// The owner read the chat up to `upTo` (its newest reply), or it is open on screen. Never moves backwards.
    public mutating func markRead(_ sessionKey: String, upTo: Date?) {
        markedUnread.remove(sessionKey)
        guard let upTo else {
            if lastRead[sessionKey] == nil { lastRead[sessionKey] = .distantPast }
            return
        }
        lastRead[sessionKey] = max(lastRead[sessionKey] ?? .distantPast, upTo)
    }

    public mutating func markUnread(_ sessionKey: String) {
        markedUnread.insert(sessionKey)
    }

    /// What the chat list shows: the number of new replies, or a dot (nil count) when the owner marked it unread and no
    /// new reply came since. `nil` overall when the chat is read.
    public func badge(_ sessionKey: String, newReplies: Int) -> ChatUnreadBadge? {
        if newReplies > 0 { return .count(newReplies) }
        return markedUnread.contains(sessionKey) ? .dot : nil
    }
}

public enum ChatUnreadBadge: Equatable, Sendable {
    case count(Int)
    case dot

    /// What the tab and app icon badges add for this chat.
    public var weight: Int {
        switch self {
        case .count(let n): return n
        case .dot: return 1
        }
    }
}

/// The time on the right of each row in the Chats list, worded like Messages: a time today, "Yesterday", a weekday
/// this week, then a date.
public enum ChatListTime {
    /// The newest message in a chat, theirs or an agent's (notices and boundary rows don't count).
    public static func lastMessage(in messages: [ChatMessage]) -> Date? {
        messages.lazy.filter { $0.role == .user || $0.role == .assistant }.compactMap(\.timestamp).max()
    }

    public static func label(for date: Date, now: Date = Date(), calendar: Calendar = .current,
                             locale: Locale = .current) -> String {
        var calendar = calendar
        calendar.locale = locale
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, inSameDayAs: now) || date > now {
            return date.formatted(style.hour().minute())
        }
        let startOfToday = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
              let weekAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday) else {
            return date.formatted(style.month(.defaultDigits).day().year(.twoDigits))
        }
        if date >= yesterday { return "Yesterday" }
        if date >= weekAgo { return date.formatted(style.weekday(.wide)) }
        return date.formatted(style.month(.defaultDigits).day().year(.twoDigits))
    }
}

/// What the Chats list shows under a chat's name: the newest message, theirs or the agent's, as one plain line.
public struct ChatPreview: Codable, Equatable, Sendable {
    public var at: Date
    public var text: String
    /// Their own message (the list puts "You: " in front).
    public var fromOwner: Bool

    public init(at: Date, text: String, fromOwner: Bool) {
        self.at = at
        self.text = text
        self.fromOwner = fromOwner
    }

    /// The newest dated message from them or an agent that has something to show (notices, empty rows and a reply
    /// still being written are skipped).
    public static func latest(in messages: [ChatMessage]) -> ChatPreview? {
        var best: ChatPreview?
        for message in messages where (message.role == .user || message.role == .assistant) && !message.inProgress {
            guard let at = message.timestamp, at >= (best?.at ?? .distantPast) else { continue }
            let text = plainText(message)
            if !text.isEmpty { best = ChatPreview(at: at, text: text, fromOwner: message.role == .user) }
        }
        return best
    }

    /// One line of plain words: no Markdown marks, file lines or line breaks. A message with only a picture or a
    /// file says so.
    public static func plainText(_ message: ChatMessage) -> String {
        let lines = message.text.split(whereSeparator: \.isNewline)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("MEDIA:") }
            .map { line -> String in
                var line = String(line).trimmingCharacters(in: .whitespaces)
                while line.hasPrefix("#") || line.hasPrefix(">") { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
                if line.hasPrefix("- ") || line.hasPrefix("* ") { line = String(line.dropFirst(2)) }
                return line
            }
        var text = lines.joined(separator: " ")
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if text.count > 200 { text = String(text.prefix(200)) }
        if !text.isEmpty { return text }
        if let media = message.media.first {
            switch media.kind {
            case .image: return message.media.count > 1 ? "\(message.media.count) pictures" : "Picture"
            case .video: return "Video"
            case .audio: return "Audio"
            case .document: return media.name ?? "File"
            }
        }
        return message.imageCount > 0 ? (message.imageCount > 1 ? "\(message.imageCount) pictures" : "Picture") : ""
    }
}
