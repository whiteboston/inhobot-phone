import Foundation
import XCTest
@testable import InhoBotCore

/// A fake Ops board: answers requests in-process and records them.
final class FakeBoardProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data = Data()
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Reply)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    private static let lock = NSLock()

    static func reset(_ handler: @escaping (URLRequest) -> Reply) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        requests = []
    }

    static var recorded: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            request.httpBody = data
        }
        Self.lock.lock()
        Self.requests.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        let reply = handler?(request) ?? Reply(status: 500)
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        if (300..<400).contains(reply.status), let location = reply.headers["Location"], let target = URL(string: location, relativeTo: request.url) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class BoardTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    private func client(_ store: any BoardSessionStore) -> BoardClient {
        BoardClient(baseURL: base, store: store, protocolClasses: [FakeBoardProtocol.self])
    }

    // MARK: Address

    func testBoardAddressIsTheGatewayHostOnPort8443() {
        XCTAssertEqual(BoardClient.baseURL(forGateway: "wss://your-mac.tail1234.ts.net")?.absoluteString,
                       "https://your-mac.tail1234.ts.net:8443")
        XCTAssertEqual(BoardClient.baseURL(forGateway: " wss://mac.ts.net/ws?x=1 ")?.absoluteString, "https://mac.ts.net:8443")
        XCTAssertNil(BoardClient.baseURL(forGateway: ""))
    }

    // MARK: Sign-in

    func testSignInKeepsTheSessionFromTheRedirectAndNeverTheToken() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/login")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
            XCTAssertEqual(request.httpBody.map { String(decoding: $0, as: UTF8.self) }, "token=abc%2B%2F%3D-_")
            return .init(status: 303, headers: [
                "Location": "/",
                "Set-Cookie": "ops_session=v1.sig; HttpOnly; SameSite=Strict; Path=/; Max-Age=2592000; Secure",
            ])
        }
        let store = InMemoryBoardSessionStore()
        let session = try await client(store).signIn(token: " abc+/=-_ ", now: now)
        XCTAssertEqual(session.cookie, "v1.sig")
        XCTAssertEqual(session.origin, "https://mac.example.ts.net:8443")
        XCTAssertEqual(session.expiresAt, now.addingTimeInterval(2_592_000))
        let stored = try await store.load()
        XCTAssertEqual(stored, session)
        XCTAssertEqual(FakeBoardProtocol.recorded.count, 1, "the redirect is not followed")
    }

    func testWrongTokenStoresNothing() async throws {
        FakeBoardProtocol.reset { _ in .init(status: 401, body: Data("<html>That token did not match.</html>".utf8)) }
        let store = InMemoryBoardSessionStore()
        do {
            try await client(store).signIn(token: "nope")
            XCTFail("expected a rejection")
        } catch let error as BoardError {
            XCTAssertEqual(error, .signInRejected)
        }
        let stored = try await store.load()
        XCTAssertNil(stored)
    }

    // MARK: Digest

    private let digestJSON = """
    {"checked_at": "21:40", "items": [
      {"id": "openclaw-guard", "what": "Independent job monitor and delivery holds", "agent": "qa", "state": "missed", "detail": "exit 1: monitor has open incidents"},
      {"id": "blog-day-sweep", "what": "Blog day sweep ran today", "agent": "qa", "state": "checked", "detail": "ran ok 21:30"},
      {"id": "client-a-check", "what": "Client A AI-visibility check 2 PM", "agent": "analyst", "state": "checked", "detail": "ran ok 14:00"},
      {"id": "site-summaries", "what": "Site summaries 8 PM", "agent": "qa", "state": "pending", "detail": ""},
      {"id": "fc-stats", "what": "FC stats", "agent": "analyst", "state": "unconfirmed", "detail": ""},
      {"id": "board-sweep", "what": "Board sweep", "agent": "main", "state": "checked", "detail": "ran ok 21:35"}],
     "date": "2026-12-17", "today": "2026-12-17", "channels": [
      {"channel": "qa", "agent": "qa", "rows": [{"label": "Merged", "value": "4 blogs live, verified", "warn": false}, {"label": "Waiting", "value": "0 PRs for your approval", "warn": false}, {"label": "Blocked", "value": "none", "warn": false}]},
      {"channel": "content", "agent": "content", "rows": [{"label": "Next due", "value": "Nbtx Guide documentary", "warn": false}, {"label": "Stuck", "value": "1", "warn": true}]},
      {"channel": "sales", "agent": "sales", "rows": [{"label": "Sent", "value": "40 (30 new · 10 follow-ups)", "warn": false}, {"label": "Held", "value": "7", "warn": false}]},
      {"channel": "analytics", "agent": "analyst", "rows": [{"label": "Client A", "value": "3 of 3 reports in", "warn": false}]}],
     "errors": []}
    """

    func testDigestSendsTheSessionCookieAndDecodes() async throws {
        FakeBoardProtocol.reset { [digestJSON] request in
            XCTAssertEqual(request.url?.path, "/api/digests")
            XCTAssertEqual(request.url?.query, "date=2026-12-16")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(digestJSON.utf8))
        }
        let store = InMemoryBoardSessionStore(BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture))
        let digest = try await client(store).digests(date: "2026-12-16")
        XCTAssertEqual(digest.checkedAt, "21:40")
        XCTAssertEqual(digest.items.count, 6)
        XCTAssertEqual(digest.items[0].state, .missed)
    }

    func testExpiredOrForeignSessionsAreNotSent() async throws {
        FakeBoardProtocol.reset { _ in .init(status: 200) }
        for stale in [
            BoardSession(cookie: "x", origin: base.absoluteString, expiresAt: Date().addingTimeInterval(-1)),
            BoardSession(cookie: "x", origin: "https://other.ts.net:8443", expiresAt: .distantFuture),
        ] {
            do {
                _ = try await client(InMemoryBoardSessionStore(stale)).digests()
                XCTFail("expected notSignedIn")
            } catch let error as BoardError {
                XCTAssertEqual(error, .notSignedIn)
            }
        }
        XCTAssertTrue(FakeBoardProtocol.recorded.isEmpty)
    }

    func testA401EndsTheStoredSession() async throws {
        FakeBoardProtocol.reset { _ in .init(status: 401, body: Data(#"{"error": "Sign in required."}"#.utf8)) }
        let store = InMemoryBoardSessionStore(BoardSession(cookie: "old", origin: base.absoluteString, expiresAt: .distantFuture))
        do {
            _ = try await client(store).digests()
            XCTFail("expected sessionExpired")
        } catch let error as BoardError {
            XCTAssertEqual(error, .sessionExpired)
        }
        let stored = try await store.load()
        XCTAssertNil(stored)
        let state = await client(store).sessionState()
        XCTAssertEqual(state, .signedOut)
    }

    /// A Keychain that refuses reads (iPhone locked, or Face ID still checking) until told otherwise.
    private actor LockableStore: BoardSessionStore {
        var session: BoardSession?
        var locked = false
        var reads = 0
        init(_ session: BoardSession?) { self.session = session }
        func setLocked(_ value: Bool) { locked = value }
        func load() async throws -> BoardSession? {
            reads += 1
            if locked { throw KeychainCredentialStore.KeychainError.unexpectedStatus(-25308) }
            return session
        }
        func save(_ session: BoardSession) async throws { self.session = session }
        func delete() async throws { session = nil }
    }

    /// A Keychain read in a locked moment signed them out of the board over and over.
    func testALockedKeychainIsNotASignOutAndKeepsTheSession() async throws {
        FakeBoardProtocol.reset { _ in .init(status: 200) }
        let saved = BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)
        let store = LockableStore(saved)
        await store.setLocked(true)
        let board = client(store)
        let locked = await board.sessionState()
        guard case .unreadable = locked else { return XCTFail("expected unreadable, got \(locked)") }
        do {
            _ = try await board.digests()
            XCTFail("expected signInUnreadable")
        } catch let error as BoardError {
            XCTAssertEqual(error, .signInUnreadable)
        }
        XCTAssertTrue(FakeBoardProtocol.recorded.isEmpty)
        let kept = await store.session
        XCTAssertEqual(kept, saved)
        // Unlocked again: the same session works, nothing to re-enter.
        await store.setLocked(false)
        let state = await board.sessionState()
        XCTAssertEqual(state, .signedIn(saved))
    }

    func testTheSessionIsReadFromTheKeychainOnceThenRemembered() async throws {
        FakeBoardProtocol.reset { [digestJSON] _ in .init(status: 200, headers: ["Content-Type": "application/json"], body: Data(digestJSON.utf8)) }
        let saved = BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)
        let store = LockableStore(saved)
        let board = client(store)
        _ = try await board.digests()
        await store.setLocked(true)   // the iPhone locks while the app is still open
        _ = try await board.digests()
        let reads = await store.reads
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(FakeBoardProtocol.recorded.count, 2)
    }

    // MARK: Bubbles

    func testBubblesShowDoneWorkOnlyWithMissesFirst() throws {
        let digest = try JSONDecoder().decode(BoardDigest.self, from: Data(digestJSON.utf8))
        let bubbles = DayDigestPresentation.agents(digest)
        XCTAssertEqual(bubbles.map(\.agentId), ["qa", "content", "main", "sales", "analyst"],
                       "Tech has a miss so it comes first, then Content, which has a warning")
        XCTAssertEqual(bubbles[1].doneRows.map(\.label), ["Stuck"], "only the warning, not its other status rows")
        let tech = bubbles[0]
        XCTAssertFalse(tech.allGood)
        XCTAssertEqual(tech.doneRows, [DigestRow(label: "Merged", value: "4 blogs live, verified")])
        XCTAssertEqual(tech.missed.map(\.id), ["openclaw-guard"])
        XCTAssertEqual(tech.pending.map(\.id), ["site-summaries"])
        XCTAssertEqual(bubbles[3].doneRows.map(\.label), ["Sent"], "Held is status, not done work")
        XCTAssertEqual(bubbles[4].checked.map(\.id), ["client-a-check"], "unconfirmed checks are left out")

        let totals = DayDigestPresentation.totals(digest)
        XCTAssertEqual(totals, DayTotals(done: 3, missed: 1, pending: 1))
        XCTAssertEqual(totals.due, 5)
    }

    func testTechMessageForAMissedCheck() {
        let item = ChecklistItem(id: "openclaw-guard", what: "Independent job monitor", agent: "qa", state: .missed, detail: "exit 1")
        let text = DayDigestPresentation.techMessage(for: item, date: "2026-12-17")
        XCTAssertTrue(text.hasPrefix("From my Digest: Tech's daily check \"Independent job monitor\" was missed on 2026-12-17."))
        XCTAssertTrue(text.contains("Detail: exit 1"))
        XCTAssertTrue(text.contains("Check id: openclaw-guard"))
    }

    func testOneTechMessageForTheWeeksMisses() {
        let guardMiss = ChecklistItem(id: "openclaw-guard", what: "Independent job monitor", agent: "qa", state: .missed, detail: "exit 1")
        let blogMiss = ChecklistItem(id: "blog-night", what: "Night blog run", agent: "content", state: .missed)
        let text = DayDigestPresentation.techMessage(forMisses: [
            (label: "Wed Dec 16", date: "2026-12-16", missed: [blogMiss]),
            (label: "Tue Dec 15", date: "2026-12-15", missed: []),
            (label: "Mon Dec 14", date: "2026-12-14", missed: [guardMiss, blogMiss]),
        ])
        XCTAssertTrue(text.hasPrefix("From my Digest: 3 daily checks were missed between Mon Dec 14 and Wed Dec 16."))
        XCTAssertLessThan(text.range(of: "Mon Dec 14 (2026-12-14):")!.lowerBound, text.range(of: "Wed Dec 16 (2026-12-16):")!.lowerBound,
                          "oldest day first")
        XCTAssertFalse(text.contains("Tue Dec 15"), "days without misses are left out")
        XCTAssertTrue(text.contains("- Tech: Independent job monitor (check `openclaw-guard`): exit 1"))
        XCTAssertTrue(text.contains("- Content: Night blog run (check `blog-night`)\n"))
        let one = DayDigestPresentation.techMessage(forMisses: [(label: "Wed Dec 16", date: "2026-12-16", missed: [blogMiss])])
        XCTAssertTrue(one.hasPrefix("From my Digest: 1 daily check was missed on Wed Dec 16."))
    }

    func testWeekDatesRunFromTodayBackToMonday() {
        var chicago = Calendar(identifier: .gregorian)
        chicago.timeZone = TimeZone(identifier: "America/Chicago")!
        let thursday = chicago.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 15))!
        XCTAssertEqual(DayDigestPresentation.weekDates(today: thursday, calendar: chicago),
                       ["2026-12-17", "2026-12-16", "2026-12-15", "2026-12-14"])
        let monday = chicago.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 1))!
        XCTAssertEqual(DayDigestPresentation.weekDates(today: monday, calendar: chicago), ["2026-12-14"])
    }
}

final class BoardInboxTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!

    private func client() -> BoardClient {
        BoardClient(baseURL: base, store: InMemoryBoardSessionStore(BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)),
                    protocolClasses: [FakeBoardProtocol.self])
    }

    private let inboxJSON = """
    {"observed_at": "2026-12-18T01:00:00+00:00",
     "messages": [{"id": "aaaaaaaaaaaaaaaaaaaaaaaa", "kind": "message", "door": "agentmail", "label": "Support", "type": "message.received",
       "from_name": "Ann", "from_email": "ann@example.com", "subject": "Yearly?", "text": "Can I pay yearly?", "site": "",
       "received_at": "2026-12-17T20:00:00+00:00", "summary": "", "why": "", "draft": "Hi Ann, yes.", "can_reply": true,
       "can_spam": true, "code": "K7Q2MX", "not_sent": null}],
     "social": [{"id": "dddddddddddddddddddddddd", "kind": "dm", "platform": "instagram", "brand": "Touches", "author": "mia",
       "text": "U10?", "received_at": "2026-12-17T21:00:00.123+00:00", "draft": "Yes!", "code": "SQ4RTW", "not_sent": null}]}
    """

    func testInboxDecodesAndSortsNewestFirst() async throws {
        FakeBoardProtocol.reset { [inboxJSON] request in
            XCTAssertEqual(request.url?.path, "/api/inbox")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            return .init(status: 200, body: Data(inboxJSON.utf8))
        }
        let inbox = try await client().inbox()
        XCTAssertEqual(inbox.entries.map(\.id), ["social|dddddddddddddddddddddddd", "inbox|aaaaaaaaaaaaaaaaaaaaaaaa"])
        let email = inbox.entries[1]
        XCTAssertEqual(email.source, "Email · Support")
        XCTAssertTrue(email.canSpam)
        XCTAssertEqual(inbox.entries[0].source, "Instagram DM · Touches")
        XCTAssertFalse(inbox.entries[0].canSpam, "social items are never spam-able here")
        XCTAssertEqual(email.thread, [], "an email without `thread` (older board) decodes with none")
        XCTAssertEqual(inbox.entries[0].thread, [])
    }

    func testEmailThreadDecodesOldestFirstAndSkipsEmptyText() throws {
        let json = #"""
        {"messages": [{"id": "aaaaaaaaaaaaaaaaaaaaaaaa", "kind": "message", "door": "agentmail", "label": "Sales",
          "type": "message.received", "from_name": "Ann", "from_email": "ann@example.com", "subject": "Re: Your site",
          "text": "Yes please!", "site": "", "received_at": "2026-12-17T20:00:00+00:00", "summary": "", "why": "",
          "draft": "Hi Ann", "can_reply": true, "can_spam": true, "code": null, "not_sent": null,
          "thread": [{"who": "us", "at": "2026-12-15T15:00:00Z", "subject": "Your site", "text": "Want me to send the audit?"},
                     {"who": "them", "at": "", "subject": "", "text": ""},
                     {"who": "quoted", "text": "On Mon Jamie wrote: earlier"}],
          "ending": "Thanks,\nJamie\n\nExample Studio LLC, 123 Main St, Sampletown, ST 00000\nReply STOP.\n"},
          {"id": "bbbbbbbbbbbbbbbbbbbbbbbb", "kind": "message", "door": "pp-support", "label": "Chat", "type": "support.message.created",
           "from_name": "Bo", "from_email": "", "subject": "", "text": "Hi", "site": "", "received_at": "", "summary": "", "why": "",
           "draft": "Hi Bo", "can_reply": true, "can_spam": false, "code": null, "not_sent": null, "thread": [], "ending": ""}],
         "social": []}
        """#
        let inbox = try JSONDecoder().decode(BoardInbox.self, from: Data(json.utf8))
        let byId = Dictionary(uniqueKeysWithValues: inbox.entries.map { ($0.id, $0) })
        XCTAssertEqual(byId["inbox|aaaaaaaaaaaaaaaaaaaaaaaa"]?.ending,
                       "Thanks,\nJamie\n\nExample Studio LLC, 123 Main St, Sampletown, ST 00000\nReply STOP.")   // trimmed
        XCTAssertEqual(byId["inbox|bbbbbbbbbbbbbbbbbbbbbbbb"]?.ending, "")                                                  // chat: none
        let thread = byId["inbox|aaaaaaaaaaaaaaaaaaaaaaaa"]!.thread
        XCTAssertEqual(thread.map(\.who), ["us", "quoted"])
        XCTAssertTrue(thread[0].isOurs)
        XCTAssertNotNil(thread[0].date)
        XCTAssertTrue(thread[1].isQuoted)
        XCTAssertNil(thread[1].date)
    }

    func testSendReplyIsTheBoardsSignedOwnerRequest() async throws {
        var bodies: [[String: String]] = []
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/request")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "content-request")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Ops-Token"))
            bodies.append((try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]) ?? [:])
            return .init(status: 200, body: Data(#"{"receipt": "r1"}"#.utf8))
        }
        let email = InboxEntry.message(InboxMessage(id: "a1", draft: "Hi"))
        let dm = InboxEntry.social(SocialItem(id: "d1", kind: "dm", draft: "Yes"))
        try await client().sendReply(to: email, text: "Hi Ann, edited", requestId: "phone-0001")
        try await client().sendReply(to: dm, text: "Yes!", requestId: "phone-0002")
        XCTAssertEqual(bodies[0], ["action": "nudge", "request_id": "phone-0001", "reply_text": "Hi Ann, edited", "inbox": "a1"])
        XCTAssertEqual(bodies[1], ["action": "nudge", "request_id": "phone-0002", "reply_text": "Yes!", "social": "d1", "choice": "own"])
    }

    func testDiscardIsASignedHoldThatLeavesTheSlotEmpty() async throws {
        var body: [String: Any] = [:]
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/decision")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "decision")
            body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
            return .init(status: 200, body: Data(#"{"id": "content:nbtx-guide:2026-12-20:0800", "choice": "hold", "approval_identity": "ai1:abc", "request_id": "phone-0009"}"#.utf8))
        }
        let card = BoardCard(.object(["id": .string("content:nbtx-guide:2026-12-20:0800"), "kind": .string("content"),
                                      "version": .string("v1"), "approval_identity": .string("ai1:abc")]))
        try await client().discard(card, supersedes: [], requestId: "phone-0009")
        XCTAssertEqual(body["choice"] as? String, "hold")
        XCTAssertEqual(body["approval_identity"] as? String, "ai1:abc")
        XCTAssertEqual(body["request_id"] as? String, "phone-0009")
        let note = body["note"] as? String ?? ""
        XCTAssertTrue(note.hasPrefix("Discard"))
        XCTAssertTrue(note.contains("don't put anything else in this slot"))
    }

    func testARefusedSendSaysWhy() async throws {
        FakeBoardProtocol.reset { _ in .init(status: 400, body: Data(#"{"error": "Invalid request"}"#.utf8)) }
        do {
            try await client().park(.message(InboxMessage(id: "a1")))
            XCTFail("expected a refusal")
        } catch let error as BoardError {
            XCTAssertEqual(error, .refused("Invalid request"))
        }
    }

    func testSupportCommandsAreHerOneLineSlackCommands() {
        let email = InboxEntry.message(InboxMessage(id: "a1", subject: "Yearly?", canSpam: true, code: "K7Q2MX"))
        let form = InboxEntry.message(InboxMessage(id: "b1", door: "leads", fromName: "Sam", canSpam: false))
        let dm = InboxEntry.social(SocialItem(id: "d1", kind: "dm", author: "mia", code: "SQ4RTW"))
        XCTAssertEqual(InboxCommand.close.text(for: email), "close K7Q2MX")
        XCTAssertEqual(InboxCommand.spam.text(for: email), "spam K7Q2MX")
        XCTAssertEqual(InboxCommand.trash.text(for: email), "trash K7Q2MX")
        XCTAssertEqual(InboxCommand.close.text(for: dm), "skip SQ4RTW")
        XCTAssertNil(InboxCommand.spam.text(for: dm))
        XCTAssertNil(InboxCommand.close.text(for: form), "no code: the app uses the board's own Done instead")
        XCTAssertEqual(InboxCommand.changeRequest(for: email, note: " shorter please "), "Change the draft reply for K7Q2MX: shorter please")
        XCTAssertEqual(InboxCommand.changeRequest(for: form, note: "mention the price"),
                       "Change the draft reply to Sam (board inbox item b1): mention the price")
        XCTAssertEqual(InboxCommand.changeRequest(for: dm, note: "funnier"), "Change the suggested reply for SQ4RTW: funnier")
    }

    func testPitchPlannerSupportChatIsALiveChat() {
        let chat = InboxEntry.message(InboxMessage(id: "c1", kind: "message", door: "pp-support", label: "Pitch Planner support",
                                                   type: "support.message.created"))
        let mail = InboxEntry.message(InboxMessage(id: "c2", kind: "message", door: "pp-support", label: "Pitch Planner support",
                                                   type: "support.email.received"))
        XCTAssertEqual(chat.source, "Live chat · Pitch Planner support")
        XCTAssertEqual(chat.symbolName, "bubble.left.and.bubble.right")
        XCTAssertEqual(mail.source, "Email · Pitch Planner support")
    }

    func testNBTXOwnerChatShowsAsAChat() {
        let chat = InboxEntry.message(InboxMessage(id: "c3", kind: "message", door: "nbtx-chat", label: "NBTX owner chat",
                                                   type: "nbtx.support.message_created", site: "NBTX Guide",
                                                   thread: [InboxThreadEntry(who: "us", text: "Yes, send them.")], ending: ""))
        XCTAssertEqual(chat.source, "Chat · NBTX Guide")
        XCTAssertEqual(chat.symbolName, "bubble.left.and.bubble.right")
        XCTAssertEqual(chat.thread.count, 1)
        XCTAssertTrue(chat.canReply)
        XCTAssertFalse(chat.canSpam)
    }

    func testAPersonsNBTXMessageIsListedEvenWithNoReplyButton() throws {
        let json = """
        {"messages": [
          {"id": "p1", "kind": "notice", "door": "nbtx", "label": "NBTX Guide", "type": "nbtx.contact.received", "from_name": "Ana",
           "from_email": "ana@example.test", "subject": "Question", "text": "Hi", "site": "", "received_at": "2026-12-21T18:00:00+00:00", "summary": "", "why": "", "draft": "",
           "can_reply": false, "can_spam": false, "person": true},
          {"id": "p2", "kind": "notice", "door": "nbtx", "label": "NBTX Guide", "type": "nbtx.account.created", "from_name": "", "from_email": "", "subject": "New account",
           "text": "x", "site": "", "received_at": "2026-12-21T18:00:00+00:00", "summary": "", "why": "", "draft": "",
           "can_reply": false, "can_spam": false, "person": false},
          {"id": "p3", "kind": "notice", "door": "nbtx", "label": "NBTX Guide", "type": "nbtx.account.created", "from_name": "", "from_email": "", "subject": "Older board",
           "text": "x", "site": "", "received_at": "2026-12-21T18:00:00+00:00", "summary": "", "why": "", "draft": "",
           "can_reply": false, "can_spam": false}
        ], "social": []}
        """
        let inbox = try JSONDecoder().decode(BoardInbox.self, from: Data(json.utf8))
        XCTAssertEqual(inbox.replyEntries.map(\.id), [InboxEntry.message(inbox.messages[0]).id])
        XCTAssertFalse(inbox.replyEntries[0].canReply)
    }

    func testInboxListsOnlyRepliesAndErrorsGetTheAlerts() {
        let inbox = MockBoardData.inbox()
        XCTAssertEqual(inbox.entries.count, 8)
        XCTAssertEqual(inbox.replyEntries.count, 4, "email, form, live chat and the DM")
        XCTAssertFalse(inbox.replyEntries.contains(where: \.isSocialComment), "social comments stay on the board")
        XCTAssertFalse(inbox.replyEntries.contains { $0.source.hasPrefix("Notice") }, "business submissions stay on the board")
        XCTAssertEqual(inbox.alerts.map(\.source), ["Sentry error · Pitch Planner health", "Daily health check · Pitch Planner health"])
        XCTAssertTrue(inbox.alerts.allSatisfy { !$0.canReply })
        XCTAssertEqual(inbox.replyEntries.filter(\.canSpam).count, 1)
    }

    func testAnAlertGoesToTechWithItsDetails() {
        let alert = InboxEntry.message(InboxMessage(id: "g1", kind: "alert", door: "pp-health", label: "Pitch Planner health",
                                                    type: "health.sentry.alert", subject: "TypeError in print", text: "12 events",
                                                    receivedAt: "2026-12-18T15:00:00Z", why: "New Sentry issue", canReply: false))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMM d, HH:mm"
        XCTAssertEqual(alert.techMessage(formatter: formatter), """
        From my Errors tab: Sentry error · Pitch Planner health, Dec 18, 15:00.
        TypeError in print
        12 events
        Board note: New Sentry issue
        Ops board inbox item: g1
        Please find out why, fix it if you can, and tell me what you changed.
        """)
    }
}
