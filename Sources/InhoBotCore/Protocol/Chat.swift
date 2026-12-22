import Foundation

// Chat RPC + event models. Param names follow `ChatSendParamsSchema`,
// `ChatHistoryParamsSchema` and `ChatEventSchema` in OpenClaw 2026.12.11.
// Result payloads are decoded leniently: only the fields we use are required.

/// `chat.send` params (subset). `idempotencyKey` is required and must be reused
/// verbatim when retrying the same submission after a lost acknowledgement.
public struct ChatSendParams: Codable, Sendable, Equatable {
    public var sessionKey: String
    public var agentId: String?
    public var message: String
    public var idempotencyKey: String
    /// Session id observed when the send was composed. The Gateway rejects a
    /// replayed submission against a different physical session.
    public var sessionId: String?
    /// Transcript id (`__openclaw.id`) of the message this one replies to. The
    /// agent sees that message quoted as the reply target.
    public var replyToId: String?
    /// Photos sent with the message (base64 `content`).
    public var attachments: [ChatAttachment]?

    public init(sessionKey: String, agentId: String?, message: String, idempotencyKey: String, sessionId: String? = nil,
                replyToId: String? = nil, attachments: [ChatAttachment]? = nil) {
        self.sessionKey = sessionKey
        self.agentId = agentId
        self.message = message
        self.idempotencyKey = idempotencyKey
        self.sessionId = sessionId
        self.replyToId = replyToId
        self.attachments = attachments
    }
}

/// One `chat.send` attachment (`ChatAttachmentSchema`). `content` is base64
/// (a `data:` URL prefix is also accepted by the Gateway).
public struct ChatAttachment: Codable, Sendable, Equatable {
    public var type: String
    public var mimeType: String
    public var fileName: String
    public var content: String
    public var sizeBytes: Int?
    public var width: Int?
    public var height: Int?

    public init(type: String = "image", mimeType: String, fileName: String, content: String,
                sizeBytes: Int? = nil, width: Int? = nil, height: Int? = nil) {
        self.type = type
        self.mimeType = mimeType
        self.fileName = fileName
        self.content = content
        self.sizeBytes = sizeBytes
        self.width = width
        self.height = height
    }

    /// A JPEG photo from raw bytes.
    public static func jpeg(_ data: Data, fileName: String, width: Int? = nil, height: Int? = nil) -> ChatAttachment {
        ChatAttachment(mimeType: "image/jpeg", fileName: fileName, content: data.base64EncodedString(),
                       sizeBytes: data.count, width: width, height: height)
    }
}

/// `chat.abort` params (`ChatAbortParamsSchema`): stops one run of a session.
public struct ChatAbortParams: Codable, Sendable, Equatable {
    public var sessionKey: String
    public var agentId: String?
    public var runId: String?
    public var userInitiated: Bool?

    public init(sessionKey: String, agentId: String?, runId: String?, userInitiated: Bool? = true) {
        self.sessionKey = sessionKey
        self.agentId = agentId
        self.runId = runId
        self.userInitiated = userInitiated
    }
}

/// `chat.send` acknowledgement: `{ runId, status, messageSeq? }`.
/// `status` is e.g. `started`, `in_flight`, `ok`. Acceptance only, not completion.
public struct ChatSendAck: Codable, Sendable, Equatable {
    public let runId: String?
    public let status: String?
    public let messageSeq: Int?

    public init(runId: String?, status: String?, messageSeq: Int? = nil) {
        self.runId = runId
        self.status = status
        self.messageSeq = messageSeq
    }
}

/// `chat.history` params (subset).
public struct ChatHistoryParams: Codable, Sendable, Equatable {
    public var sessionKey: String
    public var agentId: String?
    public var limit: Int?
    public var cursor: String?

    public init(sessionKey: String, agentId: String?, limit: Int? = nil, cursor: String? = nil) {
        self.sessionKey = sessionKey
        self.agentId = agentId
        self.limit = limit
        self.cursor = cursor
    }
}

public struct InFlightRun: Codable, Sendable, Equatable {
    public let runId: String
    public let text: String?
}

public struct ChatSessionInfo: Codable, Sendable, Equatable {
    public let hasActiveRun: Bool?
    public let activeRunIds: [String]?
}

/// Raw `chat.history` page. `messages` stay as JSON so we never drop fields the
/// Gateway adds; `displayMessages` is the projection the UI renders.
public struct ChatHistoryPage: Codable, Sendable, Equatable {
    public let sessionKey: String?
    public let sessionId: String?
    public let messages: [JSONValue]
    public let hasMore: Bool?
    public let olderCursor: String?
    public let inFlightRun: InFlightRun?
    public let sessionInfo: ChatSessionInfo?

    public init(
        sessionKey: String?,
        sessionId: String?,
        messages: [JSONValue],
        hasMore: Bool? = nil,
        olderCursor: String? = nil,
        inFlightRun: InFlightRun? = nil,
        sessionInfo: ChatSessionInfo? = nil
    ) {
        self.sessionKey = sessionKey
        self.sessionId = sessionId
        self.messages = messages
        self.hasMore = hasMore
        self.olderCursor = olderCursor
        self.inFlightRun = inFlightRun
        self.sessionInfo = sessionInfo
    }

    /// Runs the Gateway reports as still active for this session, or nil when
    /// the page does not say (older Gateways omit `sessionInfo`).
    public var liveRunIds: Set<String>? {
        var ids: Set<String>?
        if let active = sessionInfo?.activeRunIds {
            ids = Set(active)
        } else if sessionInfo?.hasActiveRun == false {
            ids = []
        }
        if let inFlightRun {
            ids = (ids ?? []).union([inFlightRun.runId])
        }
        return ids
    }

    /// What the chat shows: one bubble per agent reply. The notes an agent writes while it works ("Narrowing the
    /// search…") are folded into that reply's `steps`, and a reply still running is `inProgress`.
    public var displayMessages: [ChatMessage] {
        var result: [ChatMessage] = []
        for (index, raw) in messages.enumerated() {
            if let message = ChatMessage(transcriptRow: raw, fallbackIndex: index) {
                result.append(message)
            }
        }
        return ChatMessage.combineReplies(result, activeRunIds: liveRunIds)
    }
}

/// A row the UI renders.
public struct ChatMessage: Identifiable, Sendable, Equatable, Hashable {
    public enum Role: String, Sendable, Codable {
        case user
        case assistant
        /// Synthetic boundary rows (compaction, reset) and notices.
        case system
    }

    /// The quoted message a user message replied to.
    public struct ReplyPreview: Sendable, Equatable, Hashable {
        public var text: String
        public var senderLabel: String?

        public init(text: String, senderLabel: String? = nil) {
            self.text = text
            self.senderLabel = senderLabel
        }
    }

    public var id: String
    public var role: Role
    public var text: String
    public var timestamp: Date?
    /// The Gateway's transcript id (`__openclaw.id`): what `replyToId` names.
    public var transcriptId: String?
    public var replyPreview: ReplyPreview?
    /// Photos in the message: every image block, including those in `media`. The ones without a Gateway address
    /// (history keeps no bytes for them) show as a "Photo" label.
    public var imageCount: Int
    /// Pictures and files the Gateway serves, oldest first (shown in the bubble).
    public var media: [ChatMedia]
    /// The agent run that wrote it (`__openclaw.runId`): every note of one reply shares it.
    public var runId: String?
    /// Notes the agent wrote earlier in this reply, oldest first ("N steps", tap to see them).
    public var steps: [String]
    /// The reply is still being written: `text` is the latest step, not the answer.
    public var inProgress: Bool

    public init(id: String, role: Role, text: String, timestamp: Date? = nil, transcriptId: String? = nil,
                replyPreview: ReplyPreview? = nil, imageCount: Int = 0, media: [ChatMedia] = [], runId: String? = nil,
                steps: [String] = [], inProgress: Bool = false) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
        self.transcriptId = transcriptId
        self.replyPreview = replyPreview
        self.imageCount = imageCount
        self.media = media
        self.runId = runId
        self.steps = steps
        self.inProgress = inProgress
    }

    /// Replies that mean "nothing to say": hidden in every chat.
    public static let silentReplies: Set<String> = ["NO_REPLY", "HEARTBEAT_OK"]

    public static func isSilent(_ text: String) -> Bool {
        silentReplies.contains(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// While a reply streams in: true while its text could still turn out to be a silent marker ("NO_RE…").
    public static func mightBeSilent(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && silentReplies.contains { $0.hasPrefix(trimmed) }
    }

    /// Folds an agent's notes from one run into a single reply: the last note is the answer, the earlier ones its
    /// steps. A run still going (in `activeRunIds`) is marked `inProgress`. Rows without a run id stay as they are.
    public static func combineReplies(_ rows: [ChatMessage], activeRunIds: Set<String>?) -> [ChatMessage] {
        var result: [ChatMessage] = []
        for row in rows {
            if row.role == .assistant, let runId = row.runId, var previous = result.last,
               previous.role == .assistant, previous.runId == runId {
                previous.steps.append(contentsOf: row.steps)
                previous.steps.append(previous.text)
                previous.text = row.text
                previous.id = row.id
                previous.transcriptId = row.transcriptId
                previous.timestamp = row.timestamp ?? previous.timestamp
                previous.imageCount += row.imageCount
                let known = Set(previous.media.map(\.id))
                previous.media.append(contentsOf: row.media.filter { !known.contains($0.id) })
                result[result.count - 1] = previous
            } else {
                result.append(row)
            }
        }
        if let active = activeRunIds, !active.isEmpty {
            for index in result.indices where result[index].role == .assistant {
                if let runId = result[index].runId, active.contains(runId) { result[index].inProgress = true }
            }
        }
        return result
    }

    /// Builds a display row from a `chat.history` entry. Returns nil for rows
    /// that have nothing to show (tool rows, hidden rows, empty assistant turns).
    public init?(transcriptRow raw: JSONValue, fallbackIndex: Int) {
        guard let object = raw.objectValue else { return nil }
        let meta = object["__openclaw"]
        let transcriptId = meta?["id"]?.stringValue
        let seq = meta?["seq"]?.int64Value
        let rowId = "\(transcriptId ?? "row")#\(seq.map(String.init) ?? "-")#\(fallbackIndex)"

        if object["display"]?.boolValue == false { return nil }

        if let kind = meta?["kind"]?.stringValue {
            switch kind {
            case "compaction":
                self.init(id: rowId, role: .system, text: "Earlier context was compacted.", timestamp: ChatMessage.timestamp(from: object))
                return
            case "reset":
                self.init(id: rowId, role: .system, text: "Session reset.", timestamp: ChatMessage.timestamp(from: object))
                return
            default:
                break
            }
        }

        let role: Role
        switch object["role"]?.stringValue {
        case "user": role = .user
        case "assistant": role = .assistant
        default: return nil
        }

        let rawText = ChatMessage.extractText(from: raw)
        let text = role == .assistant ? ChatMessage.hidingMediaLines(rawText) : ProjectChats.shownText(rawText)
        let images = ChatMessage.imageCount(in: raw)
        let media = ChatMedia.parse(message: raw)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || images > 0 || !media.isEmpty else { return nil }
        if role == .assistant, images == 0, media.isEmpty, ChatMessage.isSilent(text) { return nil }
        let preview = (object["replyToPreview"] ?? meta?["replyToPreview"]).flatMap { value -> ReplyPreview? in
            guard let quoted = value["text"]?.stringValue, !quoted.isEmpty else { return nil }
            return ReplyPreview(text: quoted, senderLabel: value["senderLabel"]?.stringValue)
        }
        self.init(id: rowId, role: role, text: text, timestamp: ChatMessage.timestamp(from: object),
                  transcriptId: transcriptId, replyPreview: preview, imageCount: images, media: media,
                  runId: role == .assistant ? meta?["runId"]?.stringValue : nil)
    }

    /// Image blocks in a message's content, or its `media` list.
    public static func imageCount(in message: JSONValue) -> Int {
        let blocks = message["content"]?.arrayValue ?? []
        let inline = blocks.filter { block in
            let type = block["type"]?.stringValue ?? ""
            return type == "image" || type == "input_image" || type == "image_url"
        }.count
        if inline > 0 { return inline }
        let media = (message["media"] ?? message["__openclaw"]?["media"])?.arrayValue ?? []
        return media.filter { ($0["mimeType"]?.stringValue ?? $0["type"]?.stringValue ?? "").hasPrefix("image") }.count
    }

    /// Visible text of a message object: string `content`, or the concatenated
    /// `text` blocks of a content array, or a top-level `text` field.
    public static func extractText(from message: JSONValue) -> String {
        if let content = message["content"] {
            if let string = content.stringValue { return string }
            if let blocks = content.arrayValue {
                let parts = blocks.compactMap { block -> String? in
                    if let string = block.stringValue { return string }
                    let type = block["type"]?.stringValue
                    guard type == nil || type == "text" || type == "output_text" else { return nil }
                    return block["text"]?.stringValue
                }
                if !parts.isEmpty { return parts.joined() }
            }
        }
        return message["text"]?.stringValue ?? ""
    }

    static func timestamp(from object: [String: JSONValue]) -> Date? {
        guard let ms = (object["timestamp"] ?? object["ts"])?.doubleValue else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }
}

/// `chat` event payload (union of status/delta/final/aborted/error).
public struct ChatEvent: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case status, delta, final, aborted, error, unknown

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: raw) ?? .unknown
        }

        public var isTerminal: Bool { self == .final || self == .aborted || self == .error }
    }

    public let runId: String
    public let sessionKey: String
    public let agentId: String?
    /// Run-local payload sequence. Can skip numbers (pacing); never decreases.
    public let seq: Int
    public let state: State
    /// Full message snapshot (first text frame, replacements, terminals).
    public let message: JSONValue?
    /// Append text for `delta`, or the whole replacement when `replace == true`.
    public let deltaText: String?
    public let replace: Bool?
    public let errorMessage: String?
    public let errorKind: String?
    public let stopReason: String?
    /// Startup phase for `status` events.
    public let phase: String?

    public init(
        runId: String,
        sessionKey: String,
        agentId: String? = nil,
        seq: Int,
        state: State,
        message: JSONValue? = nil,
        deltaText: String? = nil,
        replace: Bool? = nil,
        errorMessage: String? = nil,
        errorKind: String? = nil,
        stopReason: String? = nil,
        phase: String? = nil
    ) {
        self.runId = runId
        self.sessionKey = sessionKey
        self.agentId = agentId
        self.seq = seq
        self.state = state
        self.message = message
        self.deltaText = deltaText
        self.replace = replace
        self.errorMessage = errorMessage
        self.errorKind = errorKind
        self.stopReason = stopReason
        self.phase = phase
    }
}
