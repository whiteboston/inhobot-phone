import XCTest
@testable import InhoBotCore

final class ChangeRequestsTests: XCTestCase {
    func testSendBacksAndMessagesWithTheAgentsAnswer() {
        let board = MockFeedData.board(today: "2026-12-20")
        let all = ChangeRequests.all(board)
        // Two send-backs and two post messages; the A/B/C tap on an ask is left out.
        XCTAssertEqual(all.map(\.id), ["decision-eee", "decision-ccc", "request-bbb", "request-ddd"])

        let pending = all[0]
        XCTAssertEqual(pending.kind, .sendBack)
        XCTAssertEqual(pending.status, .working)
        XCTAssertEqual(pending.brand, "touches")
        XCTAssertEqual(pending.text, "Drop the voice-over, keep the music.")
        XCTAssertEqual(pending.reply, "")               // a null detail is no answer

        let done = all[1]
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.reply, "v1 shows one market per slide, with bigger text.")
        XCTAssertEqual(done.agentName, "Content")
        XCTAssertEqual(done.item, "2026-12-20-nbtx-guide-video-holiday-markets-v0")

        XCTAssertEqual(all[2].status, .waiting)         // no answer yet
        XCTAssertEqual(all[2].brand, "whiteboston")     // from the card
        XCTAssertEqual(all[3].status, .done)
        XCTAssertEqual(all.filter(\.status.isOpen).count, 2)
    }

    func testGroupedByPostAndThreadOldestFirst() {
        let board = MockFeedData.board(today: "2026-12-20")
        let all = ChangeRequests.all(board)
        let posts = ChangeRequests.posts(all, board: board)
        XCTAssertEqual(posts.map(\.slot), ["content:touches:2026-12-17:1500", "content:nbtx-guide:2026-12-20:1200",
                                           "content:whiteboston:2026-12-20:1000", "content:touches:2026-12-20:0900"])
        // A post still on the board takes its current name; one that left takes the name it had.
        XCTAssertEqual(posts[1].title, "Holiday markets")
        XCTAssertEqual(posts[1].version, "v1")
        XCTAssertEqual(posts[0].title, "No steps")
        XCTAssertEqual(posts[0].openCount, 1)
        XCTAssertEqual(ChangeRequests.thread("content:touches:2026-12-20:0900", in: all).map(\.id), ["request-ddd"])
    }

    func testStatusWords() {
        XCTAssertEqual(ChangeRequests.sendBackStatus("not_applied"), .notDone)
        XCTAssertEqual(ChangeRequests.sendBackStatus("superseded"), .replaced)
        XCTAssertEqual(ChangeRequests.sendBackStatus("pending-coordinator-reconciliation"), .working)
        XCTAssertEqual(ChangeRequests.messageStatus("", cancelled: true), .cancelled)
        XCTAssertEqual(ChangeRequests.messageStatus("not_done", cancelled: false), .notDone)
        XCTAssertEqual(ChangeRequests.messageStatus("claimed", cancelled: false), .working)
        XCTAssertEqual(ChangeRequests.brand("", "", slot: "2026-12-20/nbtx-guide/12:00", card: nil), "nbtx-guide")
    }

    func testRuleSwitchWordsAndShownText() {
        let note = ChangeRequest.note("  Paraphrase my lines  ", rule: true)
        XCTAssertEqual(note, ChangeRequest.rulePrefix + "Paraphrase my lines")
        XCTAssertEqual(ChangeRequest.note("Just this one", rule: false), "Just this one")
        let request = ChangeRequest(id: "r", slot: "s", kind: .message, item: "", brand: "jl", text: note, askedAt: .distantPast, status: .waiting)
        XCTAssertTrue(request.isRule)
        XCTAssertEqual(request.shownText, "Paraphrase my lines")
    }

    func testTitlesDropDatesAndReadTheVersionFromFileNames() {
        let jl = BoardCard(.object(["kind": .string("content"), "item": .string("jl-2026-12-23-fifth-post-reel"),
                                    "media": .array([.object(["name": .string("JL-2026-12-23-structure-v4.mp4")]),
                                                     .object(["name": .string("JL-2026-12-23-reel-cover-v3.jpg")])])]))
        XCTAssertEqual(BoardFeedRules.title(jl).title, "Fifth post")
        XCTAssertEqual(BoardFeedRules.title(jl).version, "v4")
        XCTAssertEqual(ChangeRequests.itemTitle("nbtx-fb-20261220-1200-app-offers-mailer-cream-v1").title, "App offers mailer cream")
    }

    func testVersionNoteAgainstHerLastAsk() {
        let card = BoardCard(.object(["id": .string("slot"), "kind": .string("content"), "version": .string("B")]))
        func ask(_ version: String, _ status: ChangeRequest.Status, _ at: Double) -> ChangeRequest {
            ChangeRequest(id: version + "\(at)", slot: "slot", kind: .sendBack, item: "", brand: "", text: "x",
                          askedAt: Date(timeIntervalSince1970: at), status: status, version: version)
        }
        XCTAssertNil(ChangeRequests.versionNote(card, in: []))
        XCTAssertEqual(ChangeRequests.versionNote(card, in: [ask("A", .done, 10)]), .newSinceAsk(Date(timeIntervalSince1970: 10)))
        XCTAssertEqual(ChangeRequests.versionNote(card, in: [ask("A", .done, 10), ask("B", .waiting, 20)]),
                       .sameAsAsked(Date(timeIntervalSince1970: 20), open: true))
        XCTAssertEqual(ChangeRequests.versionNote(card, in: [ask("B", .notDone, 20)]), .sameAsAsked(Date(timeIntervalSince1970: 20), open: false))
    }
}
