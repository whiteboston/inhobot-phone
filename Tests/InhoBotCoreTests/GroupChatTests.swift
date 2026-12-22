import XCTest
@testable import InhoBotCore

final class GroupChatTests: XCTestCase {
    private let names = ["main": "Main", "collab": "Collab"]
    private func name(_ id: String) -> String { names[id] ?? id }

    func testSessionKeysAreSeparateFromHerOneToOneChats() {
        XCTAssertEqual(GroupChat.sessionKey(agentId: "main"), "agent:main:direct:inhobot-phone-group")
        XCTAssertNotEqual(GroupChat.sessionKey(agentId: "collab"), SessionKeys.app(agentId: "collab"))
    }

    func testTurnsAlternateStartingWithMain() {
        XCTAssertEqual((0..<4).map(GroupChat.speaker(forTurn:)), ["main", "collab", "main", "collab"])
    }

    func testPassEndsTheBackAndForth() {
        XCTAssertTrue(GroupChat.isPass("PASS"))
        XCTAssertTrue(GroupChat.isPass(" pass. \n"))
        XCTAssertTrue(GroupChat.isPass("NO_REPLY"))
        XCTAssertTrue(GroupChat.isPass(""))
        XCTAssertFalse(GroupChat.isPass("Pass the pricing idea to Sales first."))
    }

    func testBothAgentsGetHerMessageThenEachSeesTheOthersAnswer() throws {
        var thread = GroupThread()
        thread.append(GroupEntry(speaker: "owner", text: "How should we price the yearly plan?"))

        let toMain = try XCTUnwrap(thread.prompt(for: "main", turn: .answer, name: name))
        XCTAssertTrue(toMain.contains("you (Main) and Collab"))
        XCTAssertTrue(toMain.hasSuffix("Jamie: How should we price the yearly plan?"))
        let toCollab = try XCTUnwrap(thread.prompt(for: "collab", turn: .answer, name: name))
        XCTAssertTrue(toCollab.contains("you (Collab) and Main"))
        thread.markSeen(by: "main")
        thread.markSeen(by: "collab")

        thread.append(GroupEntry(speaker: "main", text: "$50 keeps it simple."))
        thread.append(GroupEntry(speaker: "collab", text: "Test $40 against $50."))

        // Main reacts to Collab's answer only: its own answer is not passed back to it.
        let react = try XCTUnwrap(thread.prompt(for: "main", turn: .react, name: name))
        XCTAssertTrue(react.hasPrefix("[Group chat: you are Main. Collab just replied."))
        XCTAssertTrue(react.contains("reply only PASS"))
        XCTAssertTrue(react.hasSuffix("Collab: Test $40 against $50."))
        XCTAssertFalse(react.contains("$50 keeps it simple"))
        thread.markSeen(by: "main")
        thread.append(GroupEntry(speaker: "main", text: "Fair, but $40 undercuts the monthly plan."))

        // Collab hasn't seen anything of Main's yet: both of Main's messages, in order.
        let unseen = thread.unseen(by: "collab").map(\.text)
        XCTAssertEqual(unseen, ["$50 keeps it simple.", "Fair, but $40 undercuts the monthly plan."])
        XCTAssertNil(GroupThread().prompt(for: "main", turn: .answer, name: name))
    }

    func testHerNextMessageCarriesTheLastReplyTheOtherAgentMissed() throws {
        var thread = GroupThread()
        thread.append(GroupEntry(speaker: "owner", text: "Idea?"))
        thread.markSeen(by: "main")
        thread.markSeen(by: "collab")
        thread.append(GroupEntry(speaker: "main", text: "A"))
        thread.append(GroupEntry(speaker: "collab", text: "B"))
        thread.markSeen(by: "main")
        thread.append(GroupEntry(speaker: "main", text: "C"))
        thread.markSeen(by: "collab")
        thread.append(GroupEntry(speaker: "collab", text: "D"))       // Main never saw D
        thread.append(GroupEntry(speaker: "owner", text: "Go with it."))

        let toMain = try XCTUnwrap(thread.prompt(for: "main", turn: .answer, name: name))
        XCTAssertTrue(toMain.hasSuffix("Collab: D\n\nJamie: Go with it."))
        let toCollab = try XCTUnwrap(thread.prompt(for: "collab", turn: .answer, name: name))
        XCTAssertTrue(toCollab.hasSuffix("Jamie: Go with it."))
        XCTAssertFalse(toCollab.contains("Main: C"))
    }

    func testTrimmingOldEntriesKeepsReadPositions() {
        var thread = GroupThread()
        for index in 0..<GroupThread.maxEntries {
            thread.append(GroupEntry(speaker: "owner", text: "\(index)"))
        }
        thread.markSeen(by: "main")
        thread.append(GroupEntry(speaker: "collab", text: "new"))
        XCTAssertEqual(thread.entries.count, GroupThread.maxEntries)
        XCTAssertEqual(thread.unseen(by: "main").map(\.text), ["new"])
    }

    func testReplyIsTheNewestAssistantMessageAfterTheBaseline() {
        let old = ChatMessage(id: "1", role: .assistant, text: "old", transcriptId: "t1")
        let prompt = ChatMessage(id: "2", role: .user, text: "prompt", transcriptId: "t2")
        let narration = ChatMessage(id: "3", role: .assistant, text: "Checking…", transcriptId: "t3")
        let answer = ChatMessage(id: "4", role: .assistant, text: "Here's my take.", transcriptId: "t4")
        XCTAssertNil(GroupThread.reply(in: [old, prompt], after: "t1"))
        XCTAssertEqual(GroupThread.reply(in: [old, prompt, narration, answer], after: "t1")?.text, "Here's my take.")
        XCTAssertEqual(GroupThread.reply(in: [prompt, answer], after: nil)?.transcriptId, "t4")
        XCTAssertEqual(GroupThread.reply(in: [answer], after: "gone-from-page")?.transcriptId, "t4")
        XCTAssertTrue({ var thread = GroupThread(); thread.append(GroupEntry(speaker: "main", text: "x", transcriptId: "t4"))
                        return thread.contains(transcriptId: "t4") }())
    }

    func testThreadSurvivesSavingAndLoading() throws {
        var thread = GroupThread()
        thread.append(GroupEntry(speaker: "owner", text: "Hi"))
        thread.markSeen(by: "collab")
        let decoded = try JSONDecoder().decode(GroupThread.self, from: JSONEncoder().encode(thread))
        XCTAssertEqual(decoded, thread)
    }
}
