import Foundation
import XCTest
@testable import InhoBotCore

final class ChatUnreadTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func reply(_ id: String, _ minutes: Double?) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, text: "r" + id, timestamp: minutes.map { t0.addingTimeInterval($0 * 60) })
    }

    private func mine(_ id: String, _ minutes: Double) -> ChatMessage {
        ChatMessage(id: id, role: .user, text: "u" + id, timestamp: t0.addingTimeInterval(minutes * 60))
    }

    func testFirstLookCountsNothingThenOnlyNewAgentReplies() {
        var state = ChatReadState()
        let before = [mine("1", 0), reply("2", 1), reply("3", 2)]
        XCTAssertEqual(state.newReplies(in: before, sessionKey: "tech"), 0)          // a new install: no flood
        XCTAssertEqual(state.lastRead["tech"], t0.addingTimeInterval(120))
        let after = before + [mine("4", 3), reply("5", 4), reply("6", nil), reply("7", 5)]
        XCTAssertEqual(state.newReplies(in: after, sessionKey: "tech"), 2)           // their own and undated rows don't count
        XCTAssertEqual(state.badge("tech", newReplies: 2), .count(2))
    }

    func testAnEmptyChatStartsReadAndCountsItsFirstReply() {
        var state = ChatReadState()
        XCTAssertEqual(state.newReplies(in: [], sessionKey: "main"), 0)
        XCTAssertEqual(state.newReplies(in: [reply("1", 0)], sessionKey: "main"), 1)
    }

    func testOpeningMarksReadAndNeverMovesBack() {
        var state = ChatReadState()
        _ = state.newReplies(in: [reply("1", 0)], sessionKey: "main")
        let later = [reply("1", 0), reply("2", 10)]
        XCTAssertEqual(state.newReplies(in: later, sessionKey: "main"), 1)
        state.markRead("main", upTo: ChatReadState.latestReply(in: later))
        XCTAssertEqual(state.newReplies(in: later, sessionKey: "main"), 0)
        state.markRead("main", upTo: t0)                                              // an older time never un-reads
        XCTAssertEqual(state.newReplies(in: later, sessionKey: "main"), 0)
        XCTAssertNil(state.badge("main", newReplies: 0))
    }

    func testMarkAsUnreadShowsADotUntilOpenedOrMarkedRead() {
        var state = ChatReadState()
        _ = state.newReplies(in: [reply("1", 0)], sessionKey: "collab")
        state.markUnread("collab")
        XCTAssertEqual(state.badge("collab", newReplies: 0), .dot)
        XCTAssertEqual(state.badge("collab", newReplies: 3), .count(3))             // a real count wins over the dot
        XCTAssertEqual(ChatUnreadBadge.dot.weight, 1)
        state.markRead("collab", upTo: nil)
        XCTAssertNil(state.badge("collab", newReplies: 0))
    }

    func testStateSurvivesSaving() throws {
        var state = ChatReadState()
        state.markRead("a", upTo: t0)
        state.markUnread("b")
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(ChatReadState.self, from: data), state)
    }

    func testTheListTimeIsTheNewestMessageHersOrTheAgents() {
        let messages = [reply("1", 0), mine("2", 5), ChatMessage(id: "3", role: .system, text: "reset", timestamp: t0.addingTimeInterval(600))]
        XCTAssertEqual(ChatListTime.lastMessage(in: messages), t0.addingTimeInterval(300))   // their message, not the notice
        XCTAssertNil(ChatListTime.lastMessage(in: []))
    }

    func testTheListTimeIsWordedLikeMessages() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let locale = Locale(identifier: "en_US")
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let now = at(19, 20, 38)                                                               // Saturday 8:38 PM
        func label(_ date: Date) -> String { ChatListTime.label(for: date, now: now, calendar: calendar, locale: locale) }
        XCTAssertEqual(label(at(19, 8, 5)).replacingOccurrences(of: "\u{202F}", with: " "), "8:05 AM")
        XCTAssertEqual(label(at(18, 23, 59)), "Yesterday")
        XCTAssertEqual(label(at(18, 0, 1)), "Yesterday")
        XCTAssertEqual(label(at(15, 12)), "Tuesday")
        XCTAssertEqual(label(at(13, 12)), "Sunday")
        XCTAssertEqual(label(at(12, 12)), "12/12/26")
    }

    func testThePreviewIsTheNewestMessageAsOnePlainLine() {
        var streaming = reply("4", 9)
        streaming.inProgress = true
        let messages = [reply("1", 0), ChatMessage(id: "2", role: .assistant, text: "## Done\n\n**3 posts** are `ready`.\nMEDIA:/tmp/a.png",
                                                    timestamp: t0.addingTimeInterval(120)), streaming]
        XCTAssertEqual(ChatPreview.latest(in: messages), ChatPreview(at: t0.addingTimeInterval(120), text: "Done 3 posts are ready.", fromOwner: false))
        let mineLast = messages + [mine("5", 10)]
        XCTAssertEqual(ChatPreview.latest(in: mineLast)?.fromOwner, true)
        XCTAssertEqual(ChatPreview.latest(in: mineLast)?.text, "u5")
        XCTAssertNil(ChatPreview.latest(in: [ChatMessage(id: "6", role: .system, text: "reset", timestamp: t0)]))
    }
}
