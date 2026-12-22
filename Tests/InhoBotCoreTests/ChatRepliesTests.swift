import XCTest
@testable import InhoBotCore

/// One bubble per agent reply: an agent's notes while it works fold into its answer.
final class ChatRepliesTests: XCTestCase {
    private func row(_ role: String, _ text: String, run: String? = nil, id: String, seq: Int, at ms: Double,
                     blocks: [JSONValue]? = nil, stop: String = "stop") -> JSONValue {
        var meta: [String: JSONValue] = ["id": .string(id), "seq": .int(Int64(seq))]
        if let run { meta["runId"] = .string(run) }
        let content = blocks ?? [.object(["type": .string("text"), "text": .string(text)])]
        return .object(["role": .string(role), "content": .array(content), "timestamp": .double(ms),
                        "stopReason": .string(stop), "__openclaw": .object(meta)])
    }

    /// Like the Tech chat on 2026-12-18: their message, several notes and tool rows, then the answer.
    private func techPage(active: [String]? = nil) -> ChatHistoryPage {
        let tool: [JSONValue] = [.object(["type": .string("toolcall"), "name": .string("exec")])]
        let messages: [JSONValue] = [
            row("user", "Why is the digest failing?", id: "u1", seq: 1, at: 1_000),
            row("assistant", "", id: "t1", seq: 2, at: 1_100, blocks: tool, stop: "toolUse"),
            row("assistant", "Narrowing the search to the digest job.", run: "r1", id: "a1", seq: 3, at: 1_200),
            row("user", "", id: "x1", seq: 4, at: 1_250, blocks: []),
            row("assistant", "", id: "t2", seq: 5, at: 1_300, blocks: tool, stop: "toolUse"),
            row("assistant", "Found it in the cron log.", run: "r1", id: "a2", seq: 6, at: 1_400),
            row("assistant", "NO_REPLY", run: "r1", id: "a3", seq: 7, at: 1_450),
            row("assistant", "The digest failed because the token expired. Fixed and re-ran.", run: "r1", id: "a4", seq: 8, at: 1_500),
            row("user", "Thanks", id: "u2", seq: 9, at: 2_000),
            row("assistant", "HEARTBEAT_OK", id: "h1", seq: 10, at: 2_100),
        ]
        return ChatHistoryPage(sessionKey: "agent:qa:direct:inhobot-phone", sessionId: "s1", messages: messages,
                               sessionInfo: active.map { ChatSessionInfo(hasActiveRun: !$0.isEmpty, activeRunIds: $0) })
    }

    func testNotesFoldIntoOneReplyWithSteps() {
        let shown = techPage(active: []).displayMessages
        XCTAssertEqual(shown.map(\.role), [.user, .assistant, .user])
        let reply = shown[1]
        XCTAssertEqual(reply.text, "The digest failed because the token expired. Fixed and re-ran.")
        XCTAssertEqual(reply.steps, ["Narrowing the search to the digest job.", "Found it in the cron log."])
        XCTAssertFalse(reply.inProgress)
        XCTAssertEqual(reply.transcriptId, "a4", "replies quote the answer, not a step")
        XCTAssertEqual(reply.timestamp, Date(timeIntervalSince1970: 1.5))
        XCTAssertEqual(reply.runId, "r1")
    }

    func testARunStillGoingIsInProgress() {
        let shown = techPage(active: ["r1"]).displayMessages
        XCTAssertTrue(shown[1].inProgress)
        // An older Gateway that doesn't say: shown as done.
        XCTAssertFalse(techPage(active: nil).displayMessages[1].inProgress)
    }

    func testSeparateRunsStaySeparate() {
        let messages: [JSONValue] = [
            row("assistant", "First reply", run: "r1", id: "a1", seq: 1, at: 1_000),
            row("assistant", "Second reply", run: "r2", id: "a2", seq: 2, at: 2_000),
            row("assistant", "No run id", id: "a3", seq: 3, at: 3_000),
            row("assistant", "Also no run id", id: "a4", seq: 4, at: 4_000),
        ]
        let shown = ChatHistoryPage(sessionKey: "k", sessionId: nil, messages: messages).displayMessages
        XCTAssertEqual(shown.map(\.text), ["First reply", "Second reply", "No run id", "Also no run id"])
        XCTAssertTrue(shown.allSatisfy(\.steps.isEmpty))
    }

    func testSilentMarkers() {
        XCTAssertTrue(ChatMessage.isSilent(" NO_REPLY\n"))
        XCTAssertTrue(ChatMessage.isSilent("HEARTBEAT_OK"))
        XCTAssertFalse(ChatMessage.isSilent("NO_REPLY needed, here it is"))
        XCTAssertTrue(ChatMessage.mightBeSilent("NO_RE"))
        XCTAssertTrue(ChatMessage.mightBeSilent("HEART"))
        XCTAssertFalse(ChatMessage.mightBeSilent("No worries"))
        XCTAssertFalse(ChatMessage.mightBeSilent(""))
        XCTAssertTrue(GroupChat.isPass("HEARTBEAT_OK"))
    }

    func testAReplyCountsAsUnreadOnceAndOnlyWhenDone() {
        var state = ChatReadState(lastRead: ["k": Date(timeIntervalSince1970: 0.5)])
        let working = techPage(active: ["r1"]).displayMessages
        XCTAssertEqual(state.newReplies(in: working, sessionKey: "k"), 0)
        XCTAssertNil(ChatReadState.latestReply(in: working))
        let done = techPage(active: []).displayMessages
        XCTAssertEqual(state.newReplies(in: done, sessionKey: "k"), 1)
    }

    func testLiveRunKeepsEarlierNotesAsSteps() {
        func event(_ seq: Int, _ state: ChatEvent.State, _ text: String) -> ChatEvent {
            let message: JSONValue = .object(["role": .string("assistant"),
                                              "content": .array([.object(["type": .string("text"), "text": .string(text)])])])
            return ChatEvent(runId: "r1", sessionKey: "k", seq: seq, state: state, message: message)
        }
        var assembler = ChatRunAssembler()
        assembler.apply(event(1, .delta, "Narrowing"))
        assembler.apply(event(2, .delta, "Narrowing the search."))
        assembler.apply(event(3, .delta, "Found it"))
        assembler.apply(event(4, .delta, "NO_REPLY"))
        assembler.apply(event(5, .delta, "Fixed"))
        let run = assembler.apply(event(6, .final, "Fixed and re-ran."))
        XCTAssertEqual(run?.steps, ["Narrowing the search.", "Found it"])
        XCTAssertEqual(run?.text, "Fixed and re-ran.")
    }
}
