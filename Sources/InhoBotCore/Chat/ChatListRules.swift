import Foundation

/// What the Chats list shows.
public enum ChatListFilter: String, CaseIterable, Sendable, Identifiable {
    case all, unread, projects, hidden

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: "All chats"
        case .unread: "New messages"
        case .projects: "Projects"
        case .hidden: "Hidden"
        }
    }
    public var symbolName: String {
        switch self {
        case .all: "bubble.left.and.bubble.right"
        case .unread: "message.badge"
        case .projects: "folder"
        case .hidden: "eye.slash"
        }
    }
}

/// Their pinned and hidden chats, by list id ("group", an agent id or "project:<id>"). Kept on the phone.
public struct ChatListPrefs: Codable, Equatable, Sendable {
    /// In the order the owner pinned them.
    public private(set) var pinned: [String]
    public private(set) var hidden: Set<String>

    public init(pinned: [String] = [], hidden: Set<String> = []) {
        self.pinned = pinned
        self.hidden = hidden
    }

    public func isPinned(_ id: String) -> Bool { pinned.contains(id) }
    public func isHidden(_ id: String) -> Bool { hidden.contains(id) }

    /// Pinning a hidden chat shows it again.
    public mutating func setPinned(_ id: String, _ on: Bool) {
        pinned.removeAll { $0 == id }
        if on {
            pinned.append(id)
            hidden.remove(id)
        }
    }

    /// Hiding a chat also unpins it.
    public mutating func setHidden(_ id: String, _ on: Bool) {
        if on {
            hidden.insert(id)
            pinned.removeAll { $0 == id }
        } else {
            hidden.remove(id)
        }
    }
}

public struct ChatListEntry: Equatable, Sendable {
    public let id: String
    public let unread: Bool
    /// An agent there is waiting for their answer: shown even when the chat is hidden.
    public let asking: Bool
    public let isProject: Bool
    public let available: Bool
    public let at: Date?

    public init(id: String, unread: Bool = false, asking: Bool = false, isProject: Bool = false, available: Bool = true, at: Date? = nil) {
        self.id = id
        self.unread = unread
        self.asking = asking
        self.isProject = isProject
        self.available = available
        self.at = at
    }
}

public enum ChatListRules {
    /// The ids to list: pinned first (in their order), then unread, then newest to oldest; chats without a message keep
    /// their place after those, and agents not on this Gateway go last.
    public static func order(_ entries: [ChatListEntry], prefs: ChatListPrefs, filter: ChatListFilter) -> [String] {
        let shown = entries.enumerated().filter { _, entry in
            let hidden = prefs.isHidden(entry.id)
            switch filter {
            case .all: return !hidden || entry.asking
            case .unread: return !hidden && entry.unread || entry.asking
            case .projects: return !hidden && entry.isProject
            case .hidden: return hidden
            }
        }
        return shown.sorted { left, right in
            let (a, b) = (left.element, right.element)
            if a.available != b.available { return a.available }
            let (pinA, pinB) = (prefs.pinned.firstIndex(of: a.id), prefs.pinned.firstIndex(of: b.id))
            if let pinA, let pinB { return pinA < pinB }
            if (pinA != nil) != (pinB != nil) { return pinA != nil }
            if a.unread != b.unread { return a.unread }
            switch (a.at, b.at) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.offset < right.offset
            }
        }.map(\.element.id)
    }
}
