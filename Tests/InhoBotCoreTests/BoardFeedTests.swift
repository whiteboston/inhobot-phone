import XCTest
@testable import InhoBotCore

/// The Feed follows the board's own Needs-page rules (index.html).
final class BoardFeedTests: XCTestCase {
    let today = "2026-12-18"

    func testReadyForReviewMatchesTheBoard() {
        let board = MockFeedData.board(today: today)
        let ids = BoardFeedRules.readyForReview(board).map(\.id)
        XCTAssertEqual(ids, ["content:touches:\(today):0900", "content:nbtx-guide:\(today):1200", "blogs:pitch:\(today)"])
        XCTAssertFalse(ids.contains("content:jl:\(today):1500"), "their current approval takes it off")
        XCTAssertFalse(ids.contains("content:whiteboston:\(today):1000"), "their open change request: waiting on the agent")
        XCTAssertFalse(ids.contains("blogs:site-a:\(today)"), "routine blog PRs merge themselves")
        XCTAssertFalse(ids.contains { $0.hasPrefix("code:") })
    }

    func testAReplyFromTheAgentPutsItBackForReview() {
        var json = MockFeedData.decode(MockFeedData.boardJSON.replacingOccurrences(of: "TODAY", with: today))
        guard case .object(var root) = json, case .array(var requests)? = root["requests"], case .object(var request) = requests[0] else {
            return XCTFail("shape")
        }
        request["outcome"] = .object(["status": .string("made"), "at": .string("2026-12-18T12:30:00Z")])
        requests[0] = .object(request)
        root["requests"] = .array(requests)
        json = .object(root)
        let ids = BoardFeedRules.readyForReview(BoardSnapshot(json: json)).map(\.id)
        XCTAssertTrue(ids.contains("content:whiteboston:\(today):1000"))
    }

    func testOwnerAsksLeaveOutHoldsFyiAndParked() {
        let board = MockFeedData.board(today: today)
        let asks = BoardFeedRules.ownerAsks(board)
        XCTAssertEqual(asks.map(\.key), ["touches|spend|1600", "riverside-fc|story"], "spend first, then feedback")
        XCTAssertEqual(asks[0].title, "Touches 4 PM reel: needs 1,800 credits")
        XCTAssertEqual(asks[0].credits, 1800)
        XCTAssertEqual(asks[1].choices.map(\.label), ["Match recap", "Player spotlight", "Skip it"])
        XCTAssertEqual(asks[1].when(today: today), "Today · 11:00")
    }

    func testAnAnswerSentTodayTakesTheAskOff() {
        var json = MockFeedData.decode(MockFeedData.boardJSON.replacingOccurrences(of: "TODAY", with: today))
        guard case .object(var root) = json, case .array(var requests)? = root["requests"] else { return XCTFail("shape") }
        requests.append(.object(["action": .string("nudge"), "verified": .bool(true), "owner": .bool(true),
                                 "card": .string("content:riverside-fc:\(today):1100"), "answer": .string("a"),
                                 "recorded_at": .string("2026-12-18T14:00:00Z")]))
        requests.append(.object(["action": .string("nudge"), "verified": .bool(true), "owner": .bool(true),
                                 "card": .string("content:touches:\(today):1600"), "recorded_at": .string("2026-12-18T14:05:00Z"),
                                 "spend": .object(["credits": .int(1800), "ask": .string("render-1600")])]))
        root["requests"] = .array(requests)
        json = .object(root)
        let now = ISO8601DateFormatter().date(from: "2026-12-18T15:00:00Z")!
        XCTAssertEqual(BoardFeedRules.ownerAsks(BoardSnapshot(json: json), now: now).count, 0)
        let tomorrow = ISO8601DateFormatter().date(from: "2026-12-19T15:00:00Z")!
        XCTAssertEqual(BoardFeedRules.ownerAsks(BoardSnapshot(json: json), now: tomorrow).map(\.key), ["riverside-fc|story"],
                       "an answer counts for a day; the authorize stands")
    }

    func testParkedAsksStayOff() {
        var json = MockFeedData.decode(MockFeedData.boardJSON.replacingOccurrences(of: "TODAY", with: today))
        guard case .object(var root) = json else { return XCTFail("shape") }
        root["parked"] = .object(["riverside-fc|story": .object(["at": .string("2026-12-18T10:00:00Z")])])
        json = .object(root)
        XCTAssertEqual(BoardFeedRules.ownerAsks(BoardSnapshot(json: json)).map(\.key), ["touches|spend|1600"])
    }

    func testTitlesAndWhen() {
        let board = MockFeedData.board(today: today)
        let touches = board.cards[0]
        XCTAssertEqual(BoardFeedRules.title(touches).title, "Coach tips")
        XCTAssertEqual(BoardFeedRules.title(touches).version, "v2")
        XCTAssertEqual(BoardFeedRules.title(board.cards[3]).title, "Agent sites")
        XCTAssertEqual(BoardFeedRules.title(board.cards[4]).title, "How to price a pitch deck")
        XCTAssertEqual(BoardFeedRules.when(touches, today: today), "Today · 9:00 AM")
        XCTAssertEqual(BoardFeedRules.when(board.cards[4], today: today), "#412")
        XCTAssertEqual(BoardFeedRules.dayLabel("2026-12-19", today: today), "Tomorrow")
        XCTAssertEqual(BoardFeedRules.brandName("nbtx-guide"), "NBTX Guide")
        XCTAssertEqual(touches.previews.count, 2)
    }

    func testSupersedesListsHerEarlierReceipts() {
        let board = MockFeedData.board(today: today)
        let jl = board.cards.first { $0.id == "content:jl:\(today):1500" }!
        XCTAssertEqual(BoardFeedRules.supersedes(jl, in: board), ["decision-aaa"])
        XCTAssertEqual(BoardFeedRules.supersedes(board.cards[0], in: board), [])
    }

    func testReviewsAreGroupedByDayWithTodayFirst() throws {
        let rows = [("late", "2026-12-26", "15:00", ""), ("old", "2026-12-16", "review", "2026-12-16/pitch-planner/15:00"),
                    ("tomorrow", "2026-12-22", "review", "2026-12-22/pitch-planner/08:00"), ("blog", "Earlier", "", ""),
                    ("evening", "2026-12-21", "18:00", ""), ("anytime", "2026-12-21", "review", ""),
                    ("morning", "2026-12-21", "review", "2026-12-21/touches/08:00")]
        let json = "[" + rows.map { #"{"id": "\#($0.0)", "kind": "content", "date": "\#($0.1)", "run": "\#($0.2)", "origin_slot": "\#($0.3)", "queue_review": true}"# }.joined(separator: ",") + "]"
        let cards = try XCTUnwrap(try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)).arrayValue).map(BoardCard.init)
        let days = BoardFeedRules.reviewDays(cards, today: "2026-12-21")
        XCTAssertEqual(days.map(\.title), ["Today", "Tomorrow", "Sat Dec 26", "Earlier"])
        XCTAssertEqual(days.map { $0.cards.map(\.id) }, [["morning", "evening", "anytime"], ["tomorrow"], ["late"], ["old", "blog"]])
        XCTAssertEqual(BoardFeedRules.when(days[0].cards[0], today: "2026-12-21"), "Today · 8:00 AM")
        XCTAssertEqual(BoardFeedRules.when(days[0].cards[2], today: "2026-12-21"), "Today")
    }

    /// A daily reel read "Late: still needs your OK" on Today with nothing on the Feed.
    func testDailyReelIsReadyForReviewOnlyWhenSheCanApproveIt() throws {
        func board(identity: String) throws -> BoardSnapshot {
            let json = #"{"cards": [{"id": "2026-12-21/sample-world/09:00", "kind": "content", "brand": "sample-world", "format": "library-reel", "state": "review", "item": "library-1", "date": "2026-12-21", "run": "09:00", "approval_identity": "\#(identity)"}]}"#
            return BoardSnapshot(json: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
        }
        XCTAssertEqual(BoardFeedRules.readyForReview(try board(identity: "ai1:abc")).map(\.item), ["library-1"])
        XCTAssertEqual(BoardFeedRules.readyForReview(try board(identity: "")).count, 0)
        XCTAssertEqual(BoardFeedRules.listed(try board(identity: "ai1:abc")).count, 0, "still not on the Needs list")
    }

    func testSalesPendingAndLeads() {
        let sales = MockFeedData.sales()
        XCTAssertTrue(sales.isFinalBatch)
        XCTAssertEqual(sales.pending.map(\.key), ["k1", "k2"],
                       "approved, already-sent and approved-template emails are left out")
        XCTAssertEqual(sales.pending[1].subject, "Re: your listings page")
        XCTAssertEqual(sales.pending[0].step, "1")
        XCTAssertEqual(sales.approvedWaiting, ["k3"])
        XCTAssertEqual(sales.leadsWaiting.map(\.title), ["Sample Homes Five", "Sample Realty Six"])
    }
}
