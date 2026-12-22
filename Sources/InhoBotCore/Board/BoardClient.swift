import Foundation

/// A signed-in Ops board session (the board's `ops_session` cookie). It counts
/// as the owner's browser sign-in on the board, so decisions made with it are
/// theirs, not "made by a script". The access token itself is never stored.
public struct BoardSession: Codable, Sendable, Equatable {
    public var cookie: String
    /// Board origin the session belongs to, e.g. `https://mac.tailnet.ts.net:8443`.
    public var origin: String
    public var expiresAt: Date

    public init(cookie: String, origin: String, expiresAt: Date) {
        self.cookie = cookie
        self.origin = origin
        self.expiresAt = expiresAt
    }

    public func isValid(for origin: String, now: Date = Date()) -> Bool {
        self.origin == origin && expiresAt > now
    }
}

public protocol BoardSessionStore: Sendable {
    func load() async throws -> BoardSession?
    func save(_ session: BoardSession) async throws
    func delete() async throws
}

public actor InMemoryBoardSessionStore: BoardSessionStore {
    private var session: BoardSession?

    public init(_ session: BoardSession? = nil) {
        self.session = session
    }

    public func load() async throws -> BoardSession? { session }
    public func save(_ session: BoardSession) async throws { self.session = session }
    public func delete() async throws { session = nil }
}

/// Keeps the board session in the Keychain, behind the same Face ID or
/// passcode protection as the Gateway credentials.
public struct KeychainBoardSessionStore: BoardSessionStore {
    private let keychain: KeychainCredentialStore
    private static let name = "ops-board-session"

    public init(keychain: KeychainCredentialStore) {
        self.keychain = keychain
    }

    public func load() async throws -> BoardSession? {
        guard let data = try await keychain.loadSecret(named: Self.name) else { return nil }
        return try? JSONDecoder().decode(BoardSession.self, from: data)
    }

    public func save(_ session: BoardSession) async throws {
        try await keychain.saveSecret(JSONEncoder().encode(session), named: Self.name)
    }

    public func delete() async throws {
        try await keychain.deleteSecret(named: Self.name)
    }
}

public enum BoardError: Error, Equatable, Sendable {
    case notSignedIn
    case signInRejected
    case sessionExpired
    /// The saved sign-in is there but the Keychain wouldn't open it just now (the iPhone or the app was locked, or
    /// Face ID was still checking). Not a sign-out: the session is kept and the next read tries again.
    case signInUnreadable
    case unexpectedStatus(Int)
    case refused(String)
    case badResponse(String)
    case network(String)
}

/// Talks to the Ops board over Tailscale Serve (`https://<mac>:8443`). Cookies
/// are handled by hand (no shared cookie store), redirects are not followed,
/// and only the endpoints the app needs exist here.
public actor BoardClient {
    public static let sessionCookie = "ops_session"
    /// The board's sessions last 30 days (`SESSION_SECONDS`); used when the
    /// cookie carries no Max-Age.
    public static let defaultSessionLength: TimeInterval = 30 * 86_400

    public let baseURL: URL
    /// The board's last answers on this device, when the app keeps them (`cacheRoot`).
    public nonisolated let cache: BoardCache?
    private let store: any BoardSessionStore
    private let session: URLSession
    /// The session once read or made, so later requests don't open the Keychain again (a read
    /// made while the iPhone or the app was locked failed and signed them out of the board over and over).
    private var remembered: BoardSession?

    public var origin: String { Self.origin(of: baseURL) }

    /// - Parameters:
    ///   - cacheRoot: keep the last checklist, PRs & issues and board cards under this folder (see `BoardCache`).
    ///   - protocolClasses: test stubs only.
    public init(baseURL: URL, store: any BoardSessionStore, cacheRoot: URL? = nil, protocolClasses: [AnyClass] = []) {
        self.baseURL = baseURL
        self.store = store
        self.cache = cacheRoot.map { BoardCache(root: $0, origin: Self.origin(of: baseURL)) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        if !protocolClasses.isEmpty {
            configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? [])
        }
        self.session = URLSession(configuration: configuration)
    }

    /// The board for a Gateway URL: same Mac, `https`, port 8443.
    public static func baseURL(forGateway gatewayURL: String) -> URL? {
        guard var parts = URLComponents(string: gatewayURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.host?.isEmpty == false else { return nil }
        parts.scheme = "https"
        parts.port = 8443
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    static func origin(of url: URL) -> String {
        var parts = URLComponents()
        parts.scheme = url.scheme
        parts.host = url.host
        parts.port = url.port
        return parts.string ?? url.absoluteString
    }

    // MARK: Session

    public enum SessionState: Sendable, Equatable {
        case signedIn(BoardSession)
        /// No saved session, or it ended.
        case signedOut
        /// A session may be saved but the Keychain refused the read just now (see `BoardError.signInUnreadable`).
        case unreadable(String)
    }

    /// The remembered session, else the saved one. A Keychain error is reported as `unreadable`, never as signed out.
    public func sessionState(now: Date = Date()) async -> SessionState {
        if let remembered, remembered.isValid(for: origin, now: now) { return .signedIn(remembered) }
        do {
            guard let stored = try await store.load(), stored.isValid(for: origin, now: now) else {
                remembered = nil
                return .signedOut
            }
            remembered = stored
            return .signedIn(stored)
        } catch {
            return .unreadable(String(describing: error))
        }
    }

    public func currentSession(now: Date = Date()) async -> BoardSession? {
        if case .signedIn(let current) = await sessionState(now: now) { return current }
        return nil
    }

    private func requireSession() async throws -> BoardSession {
        switch await sessionState() {
        case .signedIn(let current): return current
        case .signedOut: throw BoardError.notSignedIn
        case .unreadable: throw BoardError.signInUnreadable
        }
    }

    /// A 401: the board no longer takes this session.
    private func forgetSession() async {
        remembered = nil
        try? await store.delete()
    }

    /// Signs in with the board access token (the board's own sign-in form)
    /// and keeps the resulting session. The token is not kept.
    @discardableResult
    public func signIn(token: String, now: Date = Date()) async throws -> BoardSession {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BoardError.signInRejected }
        var request = URLRequest(url: baseURL.appending(path: "login"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        request.httpBody = Data("token=\(encoded)".utf8)
        let (_, response) = try await perform(request)
        guard (300..<400).contains(response.statusCode) else {
            if response.statusCode == 401 { throw BoardError.signInRejected }
            throw BoardError.unexpectedStatus(response.statusCode)
        }
        guard let cookie = Self.sessionCookie(in: response, now: now) else {
            throw BoardError.badResponse("The board did not start a session.")
        }
        let session = BoardSession(cookie: cookie.value, origin: origin, expiresAt: cookie.expiresAt)
        try await store.save(session)
        remembered = session
        return session
    }

    public func signOut() async throws {
        remembered = nil
        cache?.clear()
        try await store.delete()
    }

    static func sessionCookie(in response: HTTPURLResponse, now: Date) -> (value: String, expiresAt: Date)? {
        guard let header = response.value(forHTTPHeaderField: "Set-Cookie") else { return nil }
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = parts.first, first.hasPrefix(sessionCookie + "=") else { return nil }
        let value = String(first.dropFirst(sessionCookie.count + 1))
        guard !value.isEmpty else { return nil }
        var length = defaultSessionLength
        for part in parts.dropFirst() where part.lowercased().hasPrefix("max-age=") {
            if let seconds = TimeInterval(part.dropFirst("max-age=".count)), seconds > 0 { length = seconds }
        }
        return (value, now.addingTimeInterval(length))
    }

    // MARK: Endpoints

    /// `GET /api/digests?date=`: the day's done-today checklist and digest rows.
    public func digests(date: String? = nil) async throws -> BoardDigest {
        var parts = URLComponents(url: baseURL.appending(path: "api/digests"), resolvingAgainstBaseURL: false)!
        if let date { parts.queryItems = [URLQueryItem(name: "date", value: date)] }
        let data = try await authorizedGET(parts.url!)
        let digest = try Self.decodeDigest(data)
        cache?.save(data, as: Self.digestCacheName(date))
        return digest
    }

    /// The last saved checklist for `date` (nil: the last "today" read), and when it was saved.
    public nonisolated func cachedDigest(date: String? = nil) -> (digest: BoardDigest, savedAt: Date)? {
        guard let saved = cache?.load(Self.digestCacheName(date)), let digest = try? Self.decodeDigest(saved.data) else { return nil }
        return (digest, saved.savedAt)
    }

    static func digestCacheName(_ date: String?) -> String { "digest-" + (date ?? "today") }

    static func decodeDigest(_ data: Data) throws -> BoardDigest {
        do {
            return try JSONDecoder().decode(BoardDigest.self, from: data)
        } catch {
            throw BoardError.badResponse("Digest: \(error.localizedDescription)")
        }
    }

    /// `GET /api/inbox`: what waits on their reply, with send codes (their sign-in only).
    public func inbox() async throws -> BoardInbox {
        let data = try await authorizedGET(baseURL.appending(path: "api/inbox"))
        do {
            return try JSONDecoder().decode(BoardInbox.self, from: data)
        } catch {
            throw BoardError.badResponse("Inbox: \(error.localizedDescription)")
        }
    }

    /// Their Send on the board (`POST /api/request`, a signed owner request):
    /// Support sends this exact text once, after its own checks. A social
    /// reply goes as their own wording (`choice: own`).
    public func sendReply(to entry: InboxEntry, text: String, requestId: String = BoardClient.newRequestId()) async throws {
        var body: [String: String] = ["action": "nudge", "request_id": requestId, "reply_text": text]
        switch entry {
        case .message(let m): body["inbox"] = m.id
        case .social(let s):
            body["social"] = s.id
            body["choice"] = "own"
        }
        _ = try await authorizedPOST("api/request", action: "content-request", json: body)
    }

    /// The board's own Skip/Done for one item (display only: nothing is sent).
    public func park(_ entry: InboxEntry) async throws {
        _ = try await authorizedPOST("api/park", action: "park", json: ["key": entry.parkKey, "park": true])
    }

    // MARK: Feed (the board's own Needs page data and actions)

    /// `GET /api/board`: cards, decisions and their requests. `slim=1`: each past decision's saved copy of its item
    /// comes back as just its PR link, the only part the app reads, so a refresh downloads about 0.4 MB instead of 6.5
    /// MB. An older board ignores it.
    public func board() async throws -> BoardSnapshot {
        let data = try await authorizedGET(baseURL.appending(path: "api/board").appending(queryItems: [URLQueryItem(name: "slim", value: "1")]))
        let board = try Self.decodeBoard(data)
        cache?.save(data, as: "board")
        return board
    }

    /// The last saved board cards, and when they were saved.
    public nonisolated func cachedBoard() -> (board: BoardSnapshot, savedAt: Date)? {
        guard let saved = cache?.load("board"), let board = try? Self.decodeBoard(saved.data) else { return nil }
        return (board, saved.savedAt)
    }

    static func decodeBoard(_ data: Data) throws -> BoardSnapshot {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw BoardError.badResponse("Board: not JSON") }
        return BoardSnapshot(json: json)
    }

    /// `GET /api/sales`: the outreach batch and warm leads.
    public func sales() async throws -> BoardSales {
        let data = try await authorizedGET(baseURL.appending(path: "api/sales"))
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw BoardError.badResponse("Sales: not JSON") }
        return BoardSales(json: json)
    }

    /// A preview image (`/asset?path=`), with their sign-in.
    public func asset(path: String) async throws -> Data {
        // Encoded like the board's encodeURIComponent: the server's parse_qs reads "+" as a space.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
        var parts = URLComponents(url: baseURL.appending(path: "asset"), resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = "path=" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
        guard let url = parts.url else { throw BoardError.badResponse("Bad preview path") }
        return try await authorizedGET(url, accept: "image/*")
    }

    /// `GET /api/work`: open GitHub PRs and issues, from the board's last read (it re-reads GitHub in the background,
    /// at most every 10 minutes; `refresh` asks for one within the minute).
    public func work(refresh: Bool = false) async throws -> BoardWork {
        var parts = URLComponents(url: baseURL.appending(path: "api/work"), resolvingAgainstBaseURL: false)!
        if refresh { parts.queryItems = [URLQueryItem(name: "refresh", value: "1")] }
        let data = try await authorizedGET(parts.url!)
        let work = try Self.decodeWork(data)
        // Right after a board restart the list is empty while it reads GitHub: keep the last full one.
        if !(work.isEmpty && work.refreshing) { cache?.save(data, as: "work") }
        return work
    }

    /// The last saved PRs & issues, and when they were saved.
    public nonisolated func cachedWork() -> (work: BoardWork, savedAt: Date)? {
        guard let saved = cache?.load("work"), let work = try? Self.decodeWork(saved.data) else { return nil }
        return (work, saved.savedAt)
    }

    static func decodeWork(_ data: Data) throws -> BoardWork {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw BoardError.badResponse("PRs & issues: not JSON.")
        }
        return BoardWork(json: json)
    }

    /// Their answer on one PR or issue (the board's PRs tab): a note, or `go` / `check` / `skip` (the last two on
    /// issues only), with an optional note. The board writes the fixed wording for an answer and records it for
    /// Tech (QA), which applies it on GitHub. The request id makes a retry save once.
    public func sendWork(key: String, answer: String?, note: String, requestId: String) async throws {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard answer != nil || !trimmed.isEmpty else { throw BoardError.refused("Write your note first.") }
        let data = try await authorizedPOST("api/request", action: "content-request", json: [
            "action": "nudge", "work": key, "answer": answer as Any? ?? NSNull(), "note": String(trimmed.prefix(1000)),
            "request_id": requestId,
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, !reply.str("receipt").isEmpty, reply.str("request_id") == requestId else {
            throw BoardError.badResponse("The board answered without a receipt. Pull to refresh before trying again.")
        }
    }

    /// Their message on one post (the board drawer's Send, `nudge` with `card` and `note`): what the agent should
    /// change. The board saves it as their signed request; the agent's answer comes back on the same post.
    public func message(card: String, note: String, requestId: String) async throws {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BoardError.refused("Write what should change first.") }
        let data = try await authorizedPOST("api/request", action: "content-request", json: [
            "action": "nudge", "card": card, "note": String(trimmed.prefix(1000)), "request_id": requestId,
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, !reply.str("receipt").isEmpty, reply.str("request_id") == requestId else {
            throw BoardError.badResponse("The board answered without a receipt. Pull to refresh before trying again.")
        }
    }

    /// `GET /api/claude-routing`: who runs new jobs in each lane, and each account's usage.
    public func claudeRouting() async throws -> ClaudeRouting {
        let data = try await authorizedGET(baseURL.appending(path: "api/claude-routing"))
        do {
            return try JSONDecoder().decode(ClaudeRouting.self, from: data)
        } catch {
            throw BoardError.badResponse("Claude accounts: \(error.localizedDescription)")
        }
    }

    /// Their account choice for new jobs in one lane (the board's Claude page; owner sign-in only). The board first
    /// checks that the account is signed in, and changes nothing otherwise. `account` nil with `backup` turns the
    /// Content backup off. Returns the account's email, or nil when the backup was turned off.
    public func setClaudeRoute(role: String, account: String?, backup: Bool = false) async throws -> String? {
        var body: [String: Any] = ["role": role, "target": backup ? "backup" : "primary"]
        body["account"] = account ?? NSNull()
        let data = try await authorizedPOST("api/claude-routing", action: "claude-routing", json: body)
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["ok"].truthy else { throw BoardError.badResponse("The board didn't confirm the change.") }
        return reply["route"]?["email"]?.stringValue
    }

    /// The board's answer to an OpenClaw switch: the account now saved, whether anything changed, and the restart:
    /// `gateway` (it restarted itself), `requested` (safe restart asked for), `failed` or `none`.
    public struct OpenClawSwitch: Sendable, Equatable {
        public let email: String
        public let changed: Bool
        public let restart: String
    }

    /// Switch the OpenClaw bots to `pr` (account A) or `backup` (account B) (owner sign-in only). The board
    /// checks the login first and changes nothing otherwise, then restarts the gateway once the bots are idle. That
    /// can take a while, so this waits up to 150 s.
    public func setOpenClawAccount(_ account: String) async throws -> OpenClawSwitch {
        let data = try await authorizedPOST("api/openclaw-account", action: "openclaw-account", json: ["account": account], timeout: 150)
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["ok"].truthy, let email = reply["email"]?.stringValue else {
            throw BoardError.badResponse("The board didn't confirm the switch.")
        }
        return OpenClawSwitch(email: email, changed: reply["changed"].truthy, restart: reply["restart"]?.stringValue ?? "none")
    }

    /// What the Mac said after this iPhone registered for alerts. `sending` is false while the Mac has no Apple push
    /// key, with the reason in `why`.
    public struct PushStatus: Sendable, Equatable {
        public let sending: Bool
        public let why: String?

        public init(sending: Bool, why: String?) {
            self.sending = sending
            self.why = why
        }
    }

    /// Sends this iPhone's APNs token to the Mac with the alerts it wants (`chat`, `email`). No kinds removes it.
    /// Owner sign-in only; the board checks the token's form and keeps nothing else.
    public func registerPush(token: String, environment: String, kinds: [String], device: String) async throws -> PushStatus {
        let data = try await authorizedPOST("api/push/register", action: "push-register",
                                            json: ["token": token, "env": environment, "kinds": kinds, "device": device])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["ok"].truthy else { throw BoardError.badResponse("The board didn't confirm the alert settings.") }
        return PushStatus(sending: reply["sending"].truthy, why: reply["why"]?.stringValue)
    }

    /// Asks the Mac to send one test alert to this iPhone. Returns the Mac's message; a refusal throws with its reason.
    public func testPush(token: String) async throws -> String {
        let data = try await authorizedPOST("api/push/test", action: "push-test", json: ["token": token])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        return reply?["message"]?.stringValue ?? "Sent."
    }

    /// Downloads a review video (the card's `local_video_url`, `/video?item=…`) with their sign-in, to a file the
    /// caller then owns. Only the board's own `/video` path is accepted.
    public func downloadVideo(_ localVideoURL: String, to destination: URL) async throws {
        guard localVideoURL.hasPrefix("/video?item="),
              let url = URL(string: localVideoURL, relativeTo: baseURL)?.absoluteURL,
              Self.origin(of: url) == origin else { throw BoardError.badResponse("Not a board video.") }
        try await download(url, accept: "video/mp4", to: destination, missing: "This video is no longer on the board.")
    }

    /// `GET /api/drop`: the drop folder's files, newest first. Saved for the next open.
    public func dropListing() async throws -> DropListing {
        let data = try await authorizedGET(baseURL.appending(path: "api/drop"))
        let listing: DropListing
        do {
            listing = try JSONDecoder().decode(DropListing.self, from: data)
        } catch {
            throw BoardError.badResponse("Drop folder: \(error.localizedDescription)")
        }
        cache?.save(data, as: "drop")
        return listing
    }

    /// Sends one file from their phone into `~/Drop/From-Jamie` on the Mac (`POST /api/drop/upload`, their sign-in only).
    /// The board never overwrites: a name that is taken comes back with " 2". `progress` gets 0...1 as the bytes go
    /// out.
    public func uploadDropFile(_ fileURL: URL, name: String,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> DropFile {
        let current = try await requireSession()
        var request = URLRequest(url: baseURL.appending(path: "api/drop/upload"))
        request.httpMethod = "POST"
        request.timeoutInterval = 300   // with no bytes moving; a long video keeps going while they do
        request.setValue("\(Self.sessionCookie)=\(current.cookie)", forHTTPHeaderField: "Cookie")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("drop-upload", forHTTPHeaderField: "X-Ops-Action")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
        request.setValue(name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file", forHTTPHeaderField: "X-File-Name")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, fromFile: fileURL, delegate: UploadDelegate(progress: progress))
        } catch {
            throw BoardError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw BoardError.badResponse("Not an HTTP response.") }
        switch http.statusCode {
        case 200...299:
            struct Reply: Decodable { let file: DropFile }
            guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
                throw BoardError.badResponse("The board answered without the saved file.")
            }
            return reply.file
        case 401:
            await forgetSession()
            throw BoardError.sessionExpired
        case 400, 403 where Self.errorMessage(data) != nil:
            throw BoardError.refused(Self.errorMessage(data) ?? "The board refused the file.")
        case 404:
            throw BoardError.refused("The board on the Mac is older and can't take files yet.")
        default:
            throw BoardError.unexpectedStatus(http.statusCode)
        }
    }

    /// The last saved drop folder list, and when it was saved.
    public nonisolated func cachedDropListing() -> (listing: DropListing, savedAt: Date)? {
        guard let saved = cache?.load("drop"), let listing = try? JSONDecoder().decode(DropListing.self, from: saved.data)
        else { return nil }
        return (listing, saved.savedAt)
    }

    /// Downloads one drop folder file with their sign-in, to a file the caller then owns.
    public func downloadDropFile(_ file: DropFile, to destination: URL) async throws {
        try await download(dropFileURL(file.path), accept: "*/*", to: destination,
                           missing: "This file is no longer in the drop folder.")
    }

    func dropFileURL(_ path: String) -> URL {
        // Encoded like the board's encodeURIComponent: the server's parse_qs reads "+" as a space.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
        var parts = URLComponents(url: baseURL.appending(path: "drop/file"), resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = "path=" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
        return parts.url!
    }

    private func download(_ url: URL, accept: String, to destination: URL, missing: String) async throws {
        let current = try await requireSession()
        var request = URLRequest(url: url)
        request.setValue("\(Self.sessionCookie)=\(current.cookie)", forHTTPHeaderField: "Cookie")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let file: URL, response: URLResponse
        do {
            (file, response) = try await session.download(for: request, delegate: NoRedirects.shared)
        } catch {
            throw BoardError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw BoardError.badResponse("Not an HTTP response.") }
        switch http.statusCode {
        case 200: break
        case 401:
            await forgetSession()
            throw BoardError.sessionExpired
        case 403, 404: throw BoardError.refused(missing)
        default: throw BoardError.unexpectedStatus(http.statusCode)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
    }

    /// Agents' asks waiting on them (`GET /api/asks`, their sign-in only).
    public func agentAsks() async throws -> AgentAskFeed {
        let data = try await authorizedGET(baseURL.appending(path: "api/asks"))
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw BoardError.badResponse("Asks: not JSON") }
        return AgentAskFeed(json: json)
    }

    /// Agents' reports and problems (`/api/reports`), instead of Slack posts.
    public func agentPosts() async throws -> AgentPosts {
        let data = try await authorizedGET(baseURL.appending(path: "api/reports"))
        do {
            return try JSONDecoder().decode(AgentPosts.self, from: data)
        } catch {
            throw BoardError.badResponse("Reports: \(error.localizedDescription)")
        }
    }

    /// One report's full text (Markdown).
    public func agentPostText(_ id: String) async throws -> String {
        struct Reply: Decodable { let text: String }
        let data = try await authorizedGET(baseURL.appending(path: "api/reports").appending(queryItems: [URLQueryItem(name: "id", value: id)]))
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw BoardError.badResponse("Report: not readable") }
        return reply.text
    }

    /// Clears a problem or report from the app; the file stays on the Mac.
    public func closeAgentPost(_ id: String) async throws {
        _ = try await authorizedPOST("api/reports/close", action: "report-close", json: ["id": id])
    }

    /// Open leads for the top of Home, newest first.
    public func leads() async throws -> [BoardLead] {
        let data = try await authorizedGET(baseURL.appending(path: "api/leads"))
        do { return try JSONDecoder().decode(BoardLeads.self, from: data).leads } catch {
            throw BoardError.badResponse("Leads: \(error.localizedDescription)")
        }
    }

    /// Their Done on a lead: it leaves Home and its reminders stop. Nothing is sent to anyone.
    public func leadDone(_ id: String) async throws {
        _ = try await authorizedPOST("api/leads/done", action: "lead-done", json: ["id": id])
    }

    /// Them to-do list.
    public func todos() async throws -> BoardTodos {
        let data = try await authorizedGET(baseURL.appending(path: "api/todos"))
        do { return try JSONDecoder().decode(BoardTodos.self, from: data) } catch {
            throw BoardError.badResponse("To-do: \(error.localizedDescription)")
        }
    }

    public func addTodo(title: String, notes: String, due: String) async throws {
        _ = try await authorizedPOST("api/todos", action: "todo", json: ["do": "add", "title": title, "notes": notes, "due": due])
    }

    /// One change: edit (title, notes, due), sent (agent), unsend, done, reopen or remove. Nothing is sent to anyone from here.
    public func changeTodo(_ id: String, _ what: String, _ fields: [String: String] = [:]) async throws {
        var json: [String: Any] = fields
        json["do"] = what
        json["id"] = id
        _ = try await authorizedPOST("api/todos", action: "todo", json: json)
    }

    /// Project chats and the agents one can belong to (`GET /api/projects`, their sign-in only).
    public func projects() async throws -> ProjectsList {
        let data = try await authorizedGET(baseURL.appending(path: "api/projects"))
        do {
            return try JSONDecoder().decode(ProjectsList.self, from: data)
        } catch {
            throw BoardError.badResponse("Projects: \(error.localizedDescription)")
        }
    }

    /// A new project chat with the agent the owner picked; the Mac makes its ~/Drop/Projects folder and PROJECT.md.
    public func createProject(name: String, agent: String) async throws -> ProjectInfo {
        let data = try await authorizedPOST("api/projects", action: "project-new", json: ["name": name, "agent": agent])
        do {
            return try JSONDecoder().decode(ProjectCreated.self, from: data).project
        } catch {
            throw BoardError.badResponse("Projects: \(error.localizedDescription)")
        }
    }

    /// Their OK on a finished result: it leaves the Feed.
    public func dismiss(_ result: AgentAskResult) async throws {
        _ = try await authorizedPOST("api/asks/dismiss", action: "ask-dismiss", json: ["id": result.id])
    }

    /// Their one tap on an agent's ask: saved by the board as their signed receipt (a Retry with the same request id gets
    /// the same answer back). The board then wakes the agent to read it.
    public func answer(_ ask: AgentAsk, option: String, requestId: String) async throws {
        let data = try await authorizedPOST("api/asks/answer", action: "ask-answer", json: [
            "id": ask.id, "answer": option, "version": ask.version, "request_id": requestId,
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["receipt"].truthy, reply.str("id") == ask.id, reply.str("answer") == option else {
            throw BoardError.badResponse("The board answered without a receipt.")
        }
    }

    /// An A/B/C answer to an owner ask (the board's `sendChoice`).
    public func answer(_ ask: OwnerAsk, with answer: String, requestId: String) async throws {
        let data = try await authorizedPOST("api/request", action: "content-request", json: [
            "action": "nudge", "card": ask.card.id, "cards": ask.cards.map(\.id), "answer": answer, "request_id": requestId,
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["receipt"].truthy, reply.str("request_id") == requestId, reply.str("answer") == answer else {
            throw BoardError.badResponse("The board answered without a receipt.")
        }
    }

    /// Their Authorize on a credit ask (the board's `sendAuthorize`): exactly the credits asked.
    public func authorize(_ ask: OwnerAsk, requestId: String) async throws {
        guard let credits = ask.credits else { throw BoardError.refused("This ask has no credit amount.") }
        let data = try await authorizedPOST("api/request", action: "content-request", json: [
            "action": "nudge", "card": ask.card.id, "authorize": true, "credits": credits, "request_id": requestId,
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["receipt"].truthy, reply.str("request_id") == requestId,
              reply["spend"]?["credits"]?.int64Value == Int64(credits) else {
            throw BoardError.badResponse("The board answered without a receipt.")
        }
    }

    public enum Decision: String, Sendable { case approve, changes, hold }

    /// Approve / send back / hold one card (the board's `decide`). The board
    /// re-checks the identity and refuses (409) if the item changed.
    public func decide(_ card: BoardCard, _ choice: Decision, note: String?, supersedes: [String], requestId: String) async throws {
        guard !card.approvalIdentity.isEmpty else { throw BoardError.refused("This item can't be decided here.") }
        var body: [String: Any] = ["id": card.id, "choice": choice.rawValue, "version": card.version,
                                   "approval_identity": card.approvalIdentity, "request_id": requestId]
        if let note, !note.isEmpty { body["note"] = String(note.prefix(1000)) }
        if !supersedes.isEmpty { body["supersedes"] = supersedes }
        let data = try await authorizedPOST("api/decision", action: "decision", json: body)
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply.str("id") == card.id, reply.str("choice") == choice.rawValue,
              reply.str("approval_identity") == card.approvalIdentity, reply.str("request_id") == requestId else {
            throw BoardError.badResponse("The board didn't confirm the decision. Pull to refresh before trying again.")
        }
    }

    /// The post never goes out and its slot stays empty. It is the board's signed Hold, which packaging, posting and
    /// the slot filler already respect (a held item is not packaged, not moved to another slot, and its slot is not
    /// refilled), with a note telling Content not to redo it.
    public static let discardNote = "Discard (from the app): don't post this, don't make a new version, and don't put "
        + "anything else in this slot. Leave it empty. Nothing else to do."

    public func discard(_ card: BoardCard, supersedes: [String], requestId: String) async throws {
        try await decide(card, .hold, note: Self.discardNote, supersedes: supersedes, requestId: requestId)
    }

    /// Approve sales emails (`POST /api/sales/approve`): they go out at the run hour.
    public func approveSales(_ emails: [BoardSales.Email]) async throws -> Int {
        let data = try await authorizedPOST("api/sales/approve", action: "sales-approve", json: [
            "action": "approve", "items": emails.prefix(100).map { ["key": $0.key, "digest": $0.digest] },
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["ok"].truthy else { throw BoardError.badResponse("The board didn't confirm the approval.") }
        return reply["count"]?.int64Value.map(Int.init) ?? emails.count
    }

    /// Take back approved sales emails that haven't gone out yet.
    public func withdrawSales(keys: [String]) async throws -> Int {
        let data = try await authorizedPOST("api/sales/approve", action: "sales-approve", json: [
            "action": "withdraw", "items": keys.prefix(100).map { ["key": $0] },
        ])
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard let reply, reply["ok"].truthy else { throw BoardError.badResponse("The board didn't confirm the withdrawal.") }
        return reply["count"]?.int64Value.map(Int.init) ?? keys.count
    }

    public static func newRequestId() -> String {
        "phone-" + UUID().uuidString.lowercased()
    }

    private func authorizedPOST(_ path: String, action: String, json: [String: Any], timeout: TimeInterval? = nil) async throws -> Data {
        let current = try await requireSession()
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = "POST"
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("\(Self.sessionCookie)=\(current.cookie)", forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(action, forHTTPHeaderField: "X-Ops-Action")
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200...299: return data
        case 401:
            await forgetSession()
            throw BoardError.sessionExpired
        case 400, 409:
            throw BoardError.refused(Self.errorMessage(data) ?? "The board refused it. Pull to refresh: it may have changed.")
        case 403 where Self.errorMessage(data) != nil, 503 where Self.errorMessage(data) != nil:
            throw BoardError.refused(Self.errorMessage(data)!)
        default:
            throw BoardError.unexpectedStatus(response.statusCode)
        }
    }

    static func errorMessage(_ data: Data) -> String? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
    }

    private func authorizedGET(_ url: URL, accept: String = "application/json") async throws -> Data {
        let current = try await requireSession()
        var request = URLRequest(url: url)
        request.setValue("\(Self.sessionCookie)=\(current.cookie)", forHTTPHeaderField: "Cookie")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (data, response) = try await perform(request)
        switch response.statusCode {
        case 200: return data
        case 401:
            await forgetSession()
            cache?.clear()   // the saved copy belongs to a sign-in that has ended
            throw BoardError.sessionExpired
        default:
            throw BoardError.unexpectedStatus(response.statusCode)
        }
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
            guard let http = response as? HTTPURLResponse else { throw BoardError.badResponse("Not an HTTP response.") }
            return (data, http)
        } catch let error as BoardError {
            throw error
        } catch {
            throw BoardError.network(error.localizedDescription)
        }
    }
}

/// Reports an upload's progress, and like `NoRedirects` never follows a redirect.
private final class UploadDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let progress: @Sendable (Double) -> Void

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

/// Stops URLSession from following the board's sign-in redirect, so the
/// redirect's Set-Cookie can be read.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
