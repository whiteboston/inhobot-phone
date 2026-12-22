import Foundation
import XCTest
@testable import InhoBotCore

final class BoardWorkRulesTests: XCTestCase {
    private func json(_ text: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

    private func board(requests: String = "[]", decisions: String = "[]", cards: String = "[]", parked: String = "{}") -> BoardSnapshot {
        BoardSnapshot(json: json(#"{"cards": \#(cards), "decisions": \#(decisions), "requests": \#(requests), "parked": \#(parked)}"#))
    }

    func testMockGroupsFollowTheBoard() {
        let work = MockBoardData.work()
        let groups = BoardWorkRules.groups(work, board: board())
        // A ready PR first, then the issue the watcher gave up on, then the decision, then the unqueued one.
        XCTAssertEqual(groups.needsYou.map(\.number), [541, 530, 190, 64])
        XCTAssertEqual(groups.drafts.map(\.number), [91])
        XCTAssertEqual(Set(groups.working.map(\.number)), [212, 88, 74, 201])
        XCTAssertTrue(groups.working.prefix(3).allSatisfy(\.isPR))
        XCTAssertEqual(work.prs.first?.isMergeReady, true)
        XCTAssertEqual(work.issues.first?.wantsReply, true)
    }

    func testAnsweredIssueAndDecidedPRLeaveNeedsYou() {
        let work = MockBoardData.work()
        let requests = #"[{"action": "nudge", "verified": true, "owner": true, "work": "work|example/nbtxguide#190", "recorded_at": "2026-12-18T10:00:00Z", "note": "Family only"}]"#
        let cards = #"[{"id": "pr:example/pitch-planner#541", "kind": "code", "work_key": "work|example/pitch-planner#541", "version": "v1", "approval_identity": "id1"}]"#
        let decisions = #"[{"id": "pr:example/pitch-planner#541", "choice": "approve", "current": true, "owner": true}]"#
        let snapshot = board(requests: requests, decisions: decisions, cards: cards, parked: #"{"work|example/touches#64": {"at": "x"}}"#)
        let groups = BoardWorkRules.groups(work, board: snapshot)
        XCTAssertEqual(groups.needsYou.map(\.number), [530])
        XCTAssertEqual(Set(groups.waiting.map(\.number)), [541, 190])
        XCTAssertEqual(groups.parked.map(\.number), [64])
        let item = work.issues.first { $0.number == 190 }!
        let state = BoardWorkRules.answerState(item, in: snapshot, now: BoardFeedRules.time("2026-12-18T10:05:00Z")!)
        XCTAssertEqual(state?.stage, .waiting)
    }

    func testNeedsOwnerPRWaitsOnHerUntilSheAnswers() {
        // Tech's asks move to needs-owner PRs; they show under Needs you like such an issue.
        let pr = #"{"kind": "pr", "key": "work|example/touches#77", "repo": "example/touches", "number": 77, "status": "reviewing", "label": "In review", "labels": ["needs-owner"], "updated_at": "2026-12-19T09:00:00Z"}"#
        let draft = #"{"kind": "pr", "key": "work|example/touches#78", "repo": "example/touches", "number": 78, "status": "draft", "label": "Draft", "labels": ["needs-owner"]}"#
        let plain = #"{"kind": "pr", "key": "work|example/touches#79", "repo": "example/touches", "number": 79, "status": "reviewing", "label": "In review", "labels": []}"#
        let work = BoardWork(json: json(#"{"data": {"prs": [\#(pr), \#(draft), \#(plain)], "issues": [], "refreshed_at": "2026-12-19T09:00:00Z"}}"#))
        let item = work.prs[0]
        XCTAssertTrue(item.prNeedsHer)
        XCTAssertTrue(item.asksHer)
        XCTAssertTrue(item.wantsReply)
        XCTAssertFalse(item.isMergeReady)
        XCTAssertEqual(item.label, "Needs you")
        var groups = BoardWorkRules.groups(work, board: board())
        XCTAssertEqual(groups.needsYou.map(\.number), [77, 78])
        XCTAssertEqual(groups.drafts.map(\.number), [])
        XCTAssertEqual(groups.working.map(\.number), [79])
        // Their answer (a note to Tech) moves it to waiting, as on the board.
        let requests = #"[{"action": "nudge", "verified": true, "owner": true, "work": "work|example/touches#77", "recorded_at": "2026-12-19T10:00:00Z", "note": "Use the blue one"}]"#
        groups = BoardWorkRules.groups(work, board: board(requests: requests))
        XCTAssertEqual(groups.needsYou.map(\.number), [78])
        XCTAssertEqual(groups.waiting.map(\.number), [77])
    }

    func testIssueTechCouldNotDoComesBack() {
        let work = MockBoardData.work()
        let requests = #"[{"action": "nudge", "verified": true, "owner": true, "work": "work|example/nbtxguide#190", "recorded_at": "2026-12-18T10:00:00Z", "outcome": {"status": "not_done", "detail": "No access", "at": "2026-12-18T10:30:00Z"}}]"#
        let snapshot = board(requests: requests)
        let groups = BoardWorkRules.groups(work, board: snapshot)
        XCTAssertTrue(groups.needsYou.contains { $0.number == 190 })
        let item = work.issues.first { $0.number == 190 }!
        let state = BoardWorkRules.answerState(item, in: snapshot, now: BoardFeedRules.time("2026-12-18T11:00:00Z")!)
        XCTAssertEqual(state?.stage, .couldNot)
        XCTAssertTrue(state?.line().contains("Tech couldn't: No access") == true)
        // A day after Tech finished, the line goes away (as on the board).
        XCTAssertNil(BoardWorkRules.answerState(item, in: snapshot, now: BoardFeedRules.time("2026-12-19T11:00:00Z")!))
    }
}

/// Their answers on PRs and issues, against a fake board.
final class BoardWorkClientTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!

    private func client() -> BoardClient {
        let session = BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)
        return BoardClient(baseURL: base, store: InMemoryBoardSessionStore(session), protocolClasses: [FakeBoardProtocol.self])
    }

    func testSendWorkPostsTheBoardsRequest() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/request")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "content-request")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            XCTAssertEqual(body["action"] as? String, "nudge")
            XCTAssertEqual(body["work"] as? String, "work|example/touches#88")
            XCTAssertTrue(body["answer"] is NSNull)
            XCTAssertEqual(body["note"] as? String, "Please unblock")
            XCTAssertEqual(body["request_id"] as? String, "rid-1")
            return .init(status: 200, body: Data(#"{"receipt": "r1", "request_id": "rid-1"}"#.utf8))
        }
        try await client().sendWork(key: "work|example/touches#88", answer: nil, note: "  Please unblock ", requestId: "rid-1")
    }

    func testGoAheadSendsTheAnswer() async throws {
        FakeBoardProtocol.reset { request in
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            XCTAssertEqual(body["answer"] as? String, "go")
            XCTAssertEqual(body["note"] as? String, "")
            return .init(status: 200, body: Data(#"{"receipt": "r2", "request_id": "rid-2"}"#.utf8))
        }
        try await client().sendWork(key: "work|example/touches#64", answer: "go", note: "", requestId: "rid-2")
    }

    func testSendWorkNeedsWordsAndAReceipt() async {
        FakeBoardProtocol.reset { _ in .init(status: 200, body: Data(#"{"ok": true}"#.utf8)) }
        do {
            try await client().sendWork(key: "work|x#1", answer: nil, note: "   ", requestId: "rid-3")
            XCTFail("an empty note is not sent")
        } catch {
            XCTAssertEqual(error as? BoardError, .refused("Write your note first."))
        }
        do {
            try await client().sendWork(key: "work|x#1", answer: "go", note: "", requestId: "rid-4")
            XCTFail("no receipt means not saved")
        } catch {
            guard case .badResponse = error as? BoardError else { return XCTFail("\(error)") }
        }
    }

    func testRegisterPushSendsTokenAndKinds() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/push/register")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "push-register")
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            XCTAssertEqual(body["token"] as? String, "ab12")
            XCTAssertEqual(body["env"] as? String, "sandbox")
            XCTAssertEqual(body["kinds"] as? [String], ["chat", "email"])
            return .init(status: 200, body: Data(#"{"ok": true, "sending": false, "why": "No key yet."}"#.utf8))
        }
        let status = try await client().registerPush(token: "ab12", environment: "sandbox", kinds: ["chat", "email"], device: "iPhone")
        XCTAssertEqual(status, BoardClient.PushStatus(sending: false, why: "No key yet."))
    }

    func testPushTestShowsTheMacsRefusal() async {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "push-test")
            return .init(status: 409, body: Data(#"{"error": "The Mac doesn't have your Apple push key yet."}"#.utf8))
        }
        do {
            _ = try await client().testPush(token: "ab12")
            XCTFail("a refusal throws")
        } catch {
            XCTAssertEqual(error as? BoardError, .refused("The Mac doesn't have your Apple push key yet."))
        }
    }

    func testBoardAsksForTheSlimList() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/board")
            XCTAssertEqual(request.url?.query, "slim=1")
            return .init(status: 200, body: Data(#"{"cards": [], "decisions": [{"id": "a", "snapshot": {"pr_url": "https://github.com/o/r/pull/1"}}], "requests": []}"#.utf8))
        }
        let board = try await client().board()
        XCTAssertEqual(board.decisions.first?["snapshot"]?.str("pr_url"), "https://github.com/o/r/pull/1")
    }

    func testWorkReadsTheBoardsList() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/work")
            XCTAssertEqual(request.url?.query, "refresh=1")
            return .init(status: 200, body: Data(#"{"data": {"prs": [{"key": "work|a/b#1", "kind": "pr", "repo": "a/b", "number": 1, "status": "merge_ready"}], "issues": [], "refreshed_at": "2026-12-18T10:00:00Z"}, "refreshing": true, "error": null}"#.utf8))
        }
        let work = try await client().work(refresh: true)
        XCTAssertEqual(work.prs.count, 1)
        XCTAssertTrue(work.prs[0].isMergeReady)
        XCTAssertTrue(work.refreshing)
        XCTAssertNil(work.error)
    }
}
