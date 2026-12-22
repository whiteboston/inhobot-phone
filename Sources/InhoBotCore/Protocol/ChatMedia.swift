import Foundation

/// A picture or file an agent sent in a chat (pictures show inside the bubble, files open in
/// Quick Look). The Gateway keeps these as managed media and lists them as content blocks in `chat.history`:
///
/// - picture: `{type: "image", artifactId, url, openUrl, alt, mimeType, width, height, sizeBytes}`
/// - video or audio: `{type: "video" | "audio", artifactId, url, openUrl, fileName, mimeType, sizeBytes}`
/// - document (PDF and the like): `{type: "attachment", attachment: {artifactId, url, kind, label, mimeType, sizeBytes}}`
///
/// `url` is the Gateway route `/api/chat/media/outgoing/<session key>/<attachment id>/full`. It needs a ticket:
/// `artifacts.download` returns the same route with `?mediaTicket=…` (5 minutes, read scope), fetched on the
/// Gateway's own origin (`wss://host` → `https://host`).
public struct ChatMedia: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case image, video, audio, document
    }

    public var kind: Kind
    public var artifactId: String
    /// The Gateway route without a ticket (`…/full`).
    public var path: String
    /// The session the media belongs to (from its route): `artifacts.download` checks it.
    public var sessionKey: String
    public var attachmentId: String
    public var mimeType: String?
    /// Alt text (pictures), file name (video, audio) or label (documents).
    public var name: String?
    public var width: Int?
    public var height: Int?
    public var sizeBytes: Int?

    public var id: String { attachmentId }
    public var isImage: Bool { kind == .image }

    public init(kind: Kind, artifactId: String, path: String, sessionKey: String, attachmentId: String,
                mimeType: String? = nil, name: String? = nil, width: Int? = nil, height: Int? = nil, sizeBytes: Int? = nil) {
        self.kind = kind
        self.artifactId = artifactId
        self.path = path
        self.sessionKey = sessionKey
        self.attachmentId = attachmentId
        self.mimeType = mimeType
        self.name = name
        self.width = width
        self.height = height
        self.sizeBytes = sizeBytes
    }

    /// Width over height when the Gateway gave both.
    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

    static let routePrefix = "/api/chat/media/outgoing/"
    static let imageArtifactPrefix = "artifact_managed_image_"
    static let mediaArtifactPrefix = "artifact_managed_media_"

    /// The session key and attachment id in a `/api/chat/media/outgoing/<key>/<id>/full` route (a query is ignored),
    /// or nil for anything else. Mirrors the Gateway's `parseManagedOutgoingRoute`.
    public static func route(_ path: String) -> (sessionKey: String, attachmentId: String)? {
        guard let components = URLComponents(string: path), components.scheme == nil, components.host == nil else { return nil }
        let encodedPath = components.percentEncodedPath
        guard encodedPath.hasPrefix(routePrefix) else { return nil }
        let parts = encodedPath.dropFirst(routePrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[2] == "full", !parts[0].isEmpty,
              let sessionKey = String(parts[0]).removingPercentEncoding, !sessionKey.isEmpty,
              isAttachmentId(String(parts[1])) else { return nil }
        return (sessionKey, String(parts[1]).lowercased())
    }

    /// A v4 UUID, as the Gateway names managed attachments.
    static func isAttachmentId(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// One content block, or nil when it is not Gateway-served media (text, thinking, inline photo bytes…).
    public static func parse(block: JSONValue) -> ChatMedia? {
        guard let type = block["type"]?.stringValue else { return nil }
        let fields: JSONValue
        let kind: Kind
        switch type {
        case "image": kind = .image; fields = block
        case "video": kind = .video; fields = block
        case "audio": kind = .audio; fields = block
        case "attachment":
            guard let attachment = block["attachment"], attachment.objectValue != nil else { return nil }
            kind = .document; fields = attachment
        default:
            return nil
        }
        let candidates = [fields["url"]?.stringValue, fields["openUrl"]?.stringValue].compactMap { $0 }
        guard let path = candidates.first(where: { route($0) != nil }), let route = route(path) else { return nil }
        let prefix = kind == .image ? imageArtifactPrefix : mediaArtifactPrefix
        let artifactId = fields["artifactId"]?.stringValue ?? prefix + route.attachmentId
        // Like the Gateway: the artifact must name the same attachment, in the right family.
        guard artifactId.lowercased() == prefix + route.attachmentId else { return nil }
        let name = [fields["alt"], fields["fileName"], fields["label"], fields["title"]]
            .compactMap { $0?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return ChatMedia(kind: kind, artifactId: artifactId, path: path.components(separatedBy: "?")[0],
                         sessionKey: route.sessionKey, attachmentId: route.attachmentId,
                         mimeType: fields["mimeType"]?.stringValue, name: name,
                         width: fields["width"]?.int64Value.map(Int.init), height: fields["height"]?.int64Value.map(Int.init),
                         sizeBytes: fields["sizeBytes"]?.int64Value.map(Int.init))
    }

    /// Every Gateway-served picture or file in a message's content, in order, without repeats.
    public static func parse(message: JSONValue) -> [ChatMedia] {
        var seen: Set<String> = []
        return (message["content"]?.arrayValue ?? []).compactMap(parse(block:)).filter { seen.insert($0.attachmentId).inserted }
    }

    /// The address to fetch a Gateway route from: the Gateway's own origin (`wss` → `https`, `ws` → `http`), keeping
    /// the route's percent-encoding (`agent%3Acontent…`) and query (the ticket). nil for anything but a ws(s) URL.
    public static func httpURL(path: String, gateway: URL) -> URL? {
        guard var components = URLComponents(url: gateway, resolvingAgainstBaseURL: false),
              let relative = URLComponents(string: path), relative.scheme == nil, relative.host == nil,
              relative.percentEncodedPath.hasPrefix("/") else { return nil }
        switch components.scheme?.lowercased() {
        case "wss": components.scheme = "https"
        case "ws": components.scheme = "http"
        default: return nil
        }
        var base = components.percentEncodedPath
        while base.hasSuffix("/") { base.removeLast() }
        components.percentEncodedPath = base + relative.percentEncodedPath
        components.percentEncodedQuery = relative.percentEncodedQuery
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    /// A file name for saving or sharing: the name it was sent with (or "Picture"), with an extension that matches
    /// its type, and nothing that could leave the folder.
    public var fileName: String {
        let fallback: String
        switch kind {
        case .image: fallback = "Picture"
        case .video: fallback = "Video"
        case .audio: fallback = "Audio"
        case .document: fallback = "File"
        }
        var base = (name ?? fallback)
            .components(separatedBy: CharacterSet(charactersIn: "/\\:\u{0}").union(.newlines)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        if base.isEmpty { base = fallback }
        if base.count > 80 { base = String(base.prefix(80)).trimmingCharacters(in: .whitespaces) }
        guard let ext = Self.fileExtension(for: mimeType) else { return base }
        if (base as NSString).pathExtension.lowercased() == ext { return base }
        let known = ["jpg", "jpeg", "png", "gif", "webp", "heic", "mp4", "mov", "m4a", "mp3", "wav", "pdf"]
        if known.contains((base as NSString).pathExtension.lowercased()) {
            base = (base as NSString).deletingPathExtension
        }
        return base + "." + ext
    }

    static func fileExtension(for mimeType: String?) -> String? {
        switch mimeType?.lowercased().components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces) {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/heic": return "heic"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/wav", "audio/x-wav": return "wav"
        case "application/pdf": return "pdf"
        case "text/plain": return "txt"
        case "text/csv": return "csv"
        case "text/markdown": return "md"
        case "application/json": return "json"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": return "docx"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": return "xlsx"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation": return "pptx"
        default: return nil
        }
    }
}

extension ChatMessage {
    /// Drops `MEDIA:/path…` lines from an agent's text: a reply directive the agent meant as an attachment, which
    /// sometimes reaches history as plain text. The rest of the text is kept as written.
    public static func hidingMediaLines(_ text: String) -> String {
        guard text.contains("MEDIA:") else { return text }
        let lines = text.components(separatedBy: "\n")
        let kept = lines.filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("MEDIA:") else { return true }
            return trimmed.dropFirst("MEDIA:".count).trimmingCharacters(in: .whitespaces).isEmpty
        }
        guard kept.count != lines.count else { return text }
        var result = kept.joined(separator: "\n")
        while result.contains("\n\n\n") { result = result.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
