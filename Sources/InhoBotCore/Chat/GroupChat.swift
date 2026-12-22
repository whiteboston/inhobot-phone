import Foundation

/// The app's group chat with Main and Collab. The phone runs it, so no Gateway setting changes: their message goes to
/// both agents at once, then they take turns answering each other for a few turns. Each agent keeps its own private
/// session for the group (`agent:<id>:direct:inhobot-phone-group`, apart from their one-to-one chat), so it remembers
/// the whole discussion; the phone passes along only what that agent hasn't seen yet.
public enum GroupChat {
    /// The `direct:<peer>` segment of the group sessions.
    public static let peer = "inhobot-phone-group"
    /// Who's in it, in turn order: after both answer them, the first reacts to the second's answer, and so on.
    public static let members = ["main", "collab"]
    public static let ownerName = "Jamie"
    public static let ownerSpeaker = "owner"
    /// Back-and-forth turns after both answer: 0 (just both answers) to 4.
    public static let turnChoices = 0...4
    public static let defaultTurns = 2

    public static func sessionKey(agentId: String) -> String {
        "agent:\(agentId):direct:\(peer)"
    }

    /// Who speaks on back-and-forth turn `turn` (0-based).
    public static func speaker(forTurn turn: Int) -> String {
        members[turn % members.count]
    }

    /// The reply an agent gives when it has nothing to add; it ends the back-and-forth.
    public static func isPass(_ reply: String) -> Bool {
        let word = reply.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).uppercased()
        return word.isEmpty || word == "PASS" || ChatMessage.isSilent(word)
    }
}

/// One message in the group chat: theirs, or an agent's reply.
public struct GroupEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    /// `GroupChat.ownerSpeaker` for them, else the agent id.
    public var speaker: String
    public var text: String
    public var at: Date
    /// The reply's id in that agent's transcript, so a reply is never added twice.
    public var transcriptId: String?
    /// Pictures and files the agent sent with it (optional: threads saved before 2026-12-19 have none).
    public var media: [ChatMedia]?

    public init(id: String = UUID().uuidString.lowercased(), speaker: String, text: String, at: Date = Date(),
                transcriptId: String? = nil, media: [ChatMedia]? = nil) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.at = at
        self.transcriptId = transcriptId
        self.media = media?.isEmpty == true ? nil : media
    }

    public var isOwner: Bool { speaker == GroupChat.ownerSpeaker }
}

/// What each agent is asked to do with the messages passed to it.
public enum GroupTurn: Sendable, Equatable {
    /// Answer their newest message (both agents at once).
    case answer
    /// Respond to the other agent's reply.
    case react
}

/// The group chat's messages and how far each agent has read.
public struct GroupThread: Codable, Sendable, Equatable {
    public private(set) var entries: [GroupEntry] = []
    /// How many entries each agent has been shown (its own replies don't count: it wrote them).
    public private(set) var seen: [String: Int] = [:]
    /// The most entries kept on the phone; the agents keep the full discussion in their own sessions.
    public static let maxEntries = 300

    public init() {}

    public mutating func append(_ entry: GroupEntry) {
        entries.append(entry)
        let extra = entries.count - Self.maxEntries
        guard extra > 0 else { return }
        entries.removeFirst(extra)
        seen = seen.mapValues { max(0, $0 - extra) }
    }

    /// Messages from the others that `agentId` hasn't been shown yet, oldest first.
    public func unseen(by agentId: String) -> [GroupEntry] {
        let start = min(seen[agentId] ?? 0, entries.count)
        return entries[start...].filter { $0.speaker != agentId }
    }

    /// Call once a message to `agentId` was accepted: everything so far has now been passed to it.
    public mutating func markSeen(by agentId: String, upTo count: Int? = nil) {
        seen[agentId] = min(count ?? entries.count, entries.count)
    }

    public func contains(transcriptId: String) -> Bool {
        entries.contains { $0.transcriptId == transcriptId }
    }

    /// The message to send `agentId` now, or nil when it has nothing new to read.
    public func prompt(for agentId: String, turn: GroupTurn, name: (String) -> String) -> String? {
        let lines = unseen(by: agentId)
        guard !lines.isEmpty else { return nil }
        let me = name(agentId)
        let others = GroupChat.members.filter { $0 != agentId }.map(name).joined(separator: " and ")
        let header: String
        switch turn {
        case .answer:
            header = "[Group chat in the InhoBot app: \(GroupChat.ownerName), you (\(me)) and \(others). "
                + "The owner's messages go to both of you at once. Answer like a chat, a few sentences, no long reports. "
                + "Next you'll see \(others)'s answer and can build on it or push back.]"
        case .react:
            header = "[Group chat: you are \(me). \(others) just replied. Build on it, push back, or add what's missing, "
                + "in a few sentences, talking to \(others) and \(GroupChat.ownerName) directly. "
                + "If you agree and have nothing useful to add, reply only PASS.]"
        }
        let body = lines.map { entry in
            "\(entry.isOwner ? GroupChat.ownerName : name(entry.speaker)): \(entry.text)"
        }.joined(separator: "\n\n")
        return header + "\n\n" + body
    }

    /// An agent's reply in a `chat.history` page that came after `baseline` (the newest assistant message before the
    /// send), or nil. When `baseline` fell out of the page, the newest assistant message counts if it is new.
    public static func reply(in messages: [ChatMessage], after baseline: String?) -> ChatMessage? {
        let assistant = messages.filter { $0.role == .assistant && (!$0.text.isEmpty || !$0.media.isEmpty) }
        guard let newest = assistant.last else { return nil }
        guard let baseline else { return newest }
        guard newest.transcriptId ?? newest.id != baseline else { return nil }
        return newest
    }
}
