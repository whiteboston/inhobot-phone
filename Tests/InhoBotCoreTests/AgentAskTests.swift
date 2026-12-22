import Foundation
import XCTest
@testable import InhoBotCore

/// Agents' asks on their Feed and the Feed filter.
final class AgentAskTests: XCTestCase {
    private func json(_ text: String) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

    func testReadsTheBoardsAsksAndSkipsBrokenOnes() {
        let asks = AgentAsk.list(json(#"""
        {"asks": [
          {"id": "ask-0123456789ab", "agent": "nbtx", "agent_name": "NBTX", "group": "NBTX", "title": "Approve?", "body": "**Friday**",
           "options": ["Approve", "Hold"], "confirm": ["Approve"], "confirm_text": "Sends it.", "version": 3,
           "updated_at": "2026-12-19T13:00:00Z", "expires_at": null},
          {"id": "ask-0123456789ac", "agent": "support", "title": "Close the thread?", "options": ["Yes"], "version": 1},
          {"id": "ask-bad", "agent": "main", "title": "", "options": ["Yes"], "version": 1},
          {"id": "ask-0123456789ad", "agent": "main", "title": "Too many", "options": ["A", "B", "C", "D", "E"], "version": 1},
          {"id": "nope", "agent": "main", "title": "Not an ask", "options": ["A"], "version": 1}
        ]}
        """#))
        XCTAssertEqual(asks.map(\.id), ["ask-0123456789ab", "ask-0123456789ac"])
        let first = asks[0]
        XCTAssertEqual([first.agentName, first.group, String(first.version)], ["NBTX", "NBTX", "3"])
        XCTAssertTrue(first.needsConfirm("Approve"))
        XCTAssertFalse(first.needsConfirm("Hold"))
        XCTAssertNotNil(first.updatedAt)
        XCTAssertNil(first.expiresAt)
        // A Support ask sits with the Inbox when the board leaves the group out.
        XCTAssertEqual([asks[1].agentName, asks[1].group], ["Support", "Inbox"])
        XCTAssertEqual(MockFeedData.agentAsks().asks.count, 3)
        XCTAssertEqual(MockFeedData.agentAsks().results.map(\.state), [.done])
    }

    func testReadsResultsAndOpensOnlyHttpsLinks() {
        let feed = AgentAskFeed(json: json(#"""
        {"asks": [], "results": [
          {"id": "ask-0123456789ab", "agent": "nbtx", "title": "Approve?", "answer": "Approve", "state": "running", "message": "Working on it…"},
          {"id": "ask-0123456789ac", "agent": "nbtx", "title": "Approve?", "answer": "Approve", "state": "done", "message": "Saved.", "link": "https://example.com/admin/x?id=1"},
          {"id": "ask-0123456789ad", "agent": "nbtx", "title": "Approve?", "answer": "Approve", "state": "failed", "message": "No.", "link": "javascript:alert(1)"},
          {"id": "ask-0123456789ae", "agent": "nbtx", "title": "Approve?", "state": "weird"}
        ]}
        """#))
        XCTAssertEqual(feed.results.map(\.state), [.running, .done, .failed])
        XCTAssertEqual(feed.results.map(\.group), ["NBTX", "NBTX", "NBTX"])
        XCTAssertEqual(feed.results[1].link?.host, "example.com")
        XCTAssertNil(feed.results[2].link)
    }

    func testFilterChoicesCountEachGroupInOrderAndHideWithOneGroup() {
        XCTAssertNil(FeedFilter.choices([]))
        XCTAssertNil(FeedFilter.choices(["Content", "Content"]))
        let choices = FeedFilter.choices(["Inbox", "Content", "NBTX", "Content", "Zeta", "Sales", "Tech"])!
        XCTAssertEqual(choices.map(\.name), ["All", "Content", "NBTX", "Sales", "Inbox", "Tech", "Zeta"])
        XCTAssertEqual(choices.map(\.count), [7, 2, 1, 1, 1, 1, 1])
        // Their remembered choice holds while that group has items; otherwise All.
        XCTAssertEqual(FeedFilter.current("NBTX", in: ["NBTX", "Content"]), "NBTX")
        XCTAssertEqual(FeedFilter.current("NBTX", in: ["Content", "Sales"]), "All")
        XCTAssertEqual(FeedFilter.current("NBTX", in: ["NBTX", "NBTX"]), "All")
        XCTAssertEqual(FeedFilter.group(forAgent: "qa"), "Tech")
        XCTAssertEqual(FeedFilter.group(forAgent: "support"), "Inbox")
        XCTAssertEqual(FeedFilter.group(forAgent: "digital-pr"), "Digital PR")
        // The board's "Main" shows as Chief of Staff, in the filter and on the card.
        XCTAssertEqual(FeedFilter.group(forAgent: "main"), "Chief of Staff")
        XCTAssertEqual(FeedFilter.group("Main", agent: "main"), "Chief of Staff")
        XCTAssertEqual(FeedFilter.agentName("main", board: "Main"), "Chief of Staff")
        XCTAssertEqual(MockFeedData.agentAsks().asks.map(\.group), ["Content", "NBTX", "Chief of Staff"])
        XCTAssertEqual(FeedFilter.choices(["Chief of Staff", "Content"])!.map(\.name), ["All", "Content", "Chief of Staff"])
    }
}

final class AgentAskClientTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!

    private func client() -> BoardClient {
        let session = BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)
        return BoardClient(baseURL: base, store: InMemoryBoardSessionStore(session), protocolClasses: [FakeBoardProtocol.self])
    }

    private var ask: AgentAsk {
        AgentAsk(json: try! JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"id": "ask-0123456789ab", "agent": "nbtx", "title": "Approve?", "options": ["Approve", "Hold"], "version": 2}"#.utf8)))!
    }

    func testListsAsksWithHerSignIn() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/asks")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            return .init(status: 200, body: Data(#"{"asks": [{"id": "ask-0123456789ab", "agent": "main", "title": "Renew?", "options": ["Renew"], "version": 1}]}"#.utf8))
        }
        let feed = try await client().agentAsks()
        XCTAssertEqual(feed.asks.map(\.title), ["Renew?"])
        XCTAssertEqual(feed.results, [])
    }

    func testOKSendsTheDismiss() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/asks/dismiss")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "ask-dismiss")
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            XCTAssertEqual(body["id"] as? String, "ask-0123456789ab")
            return .init(status: 200, body: Data(#"{"ok": true}"#.utf8))
        }
        let result = AgentAskResult(json: try! JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"id": "ask-0123456789ab", "agent": "nbtx", "title": "Approve?", "state": "done", "message": "Saved."}"#.utf8)))!
        try await client().dismiss(result)
    }

    func testAnswerSendsHerExactChoiceWithTheVersionSheSaw() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/asks/answer")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "ask-answer")
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            XCTAssertEqual(body["id"] as? String, "ask-0123456789ab")
            XCTAssertEqual(body["answer"] as? String, "Hold")
            XCTAssertEqual(body["version"] as? Int, 2)
            XCTAssertEqual(body["request_id"] as? String, "rid-ask-1")
            return .init(status: 201, body: Data(#"{"ok": true, "id": "ask-0123456789ab", "answer": "Hold", "receipt": "request-1.json"}"#.utf8))
        }
        try await client().answer(ask, option: "Hold", requestId: "rid-ask-1")
    }

    func testAChangedAskComesBackAsTheBoardsWords() async {
        FakeBoardProtocol.reset { _ in
            .init(status: 409, body: Data(#"{"error": "The agent changed this ask since you opened it. Look at it again."}"#.utf8))
        }
        do {
            try await client().answer(ask, option: "Approve", requestId: "rid-ask-2")
            XCTFail("should refuse")
        } catch BoardError.refused(let message) {
            XCTAssertTrue(message.contains("changed this ask"))
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
