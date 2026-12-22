import Foundation
import XCTest
@testable import InhoBotCore

private let qaTarget = ChatTarget(agentId: "qa", sessionKey: "agent:qa:main")

final class StreamingTests: XCTestCase {

    func testChatSendStreamsDeltasThenFinalAndLandsInHistory() async throws {
        let server = MockGatewayServer(options: .init(replyChunkDelay: .milliseconds(10)))
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        let events = await service.chatEvents()
        await service.start()
        try await withDeadline { try await service.open(qaTarget) }

        let ack = try await withDeadline {
            try await service.send("Is the build green?", to: qaTarget, idempotencyKey: UUID().uuidString)
        }
        let runId = try XCTUnwrap(ack.runId)
        XCTAssertEqual(ack.status, "started")

        let collected = try await withDeadline { () -> (ChatRunAssembler, [ChatEvent]) in
            var assembler = ChatRunAssembler()
            var seen: [ChatEvent] = []
            for await event in events where event.runId == runId {
                seen.append(event)
                assembler.apply(event)
                if event.state.isTerminal { break }
            }
            return (assembler, seen)
        }
        let (assembler, seen) = collected
        let deltas = seen.filter { $0.state == .delta }
        XCTAssertGreaterThan(deltas.count, 3, "reply arrives in several deltas")
        XCTAssertNotNil(deltas.first?.message, "first text frame carries a snapshot")
        XCTAssertNil(deltas.last?.message, "later appends omit the snapshot")
        XCTAssertEqual(seen.last?.state, .final)

        let expected = MockGatewayServer.defaultReply("qa", "Is the build green?")
        let run = try XCTUnwrap(assembler.runs[runId])
        XCTAssertEqual(run.text, expected)
        XCTAssertEqual(run.phase, .final)

        // The partial text seen just before final equals the final text: deltas reassemble losslessly.
        var replay = ChatRunAssembler()
        for event in seen where event.state != .final { replay.apply(event) }
        XCTAssertEqual(replay.runs[runId]?.text, expected)

        let history = try await withDeadline { try await service.history(qaTarget) }
        XCTAssertEqual(history.displayMessages.map(\.role), [.user, .assistant])
        XCTAssertEqual(history.displayMessages.last?.text, expected)

        await service.stop()
        await server.shutdown()
    }

    func testWithoutSubscriptionOnlyTerminalEventsArrive() async throws {
        let server = MockGatewayServer(options: .init(replyChunkDelay: .milliseconds(5)))
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        let events = await service.chatEvents()
        await service.start()

        let ack = try await withDeadline { try await service.send("hello", to: qaTarget, idempotencyKey: UUID().uuidString) }
        let states = try await withDeadline { () -> [ChatEvent.State] in
            var states: [ChatEvent.State] = []
            for await event in events where event.runId == ack.runId {
                states.append(event.state)
                if event.state.isTerminal { break }
            }
            return states
        }
        XCTAssertEqual(states, [.final], "session-scoped-stream-deltas: deltas only for subscribed sessions")

        await service.stop()
        await server.shutdown()
    }

    func testResendWithSameIdempotencyKeyDoesNotDuplicate() async throws {
        let server = MockGatewayServer(options: .init(replyChunkDelay: .milliseconds(5)))
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()
        let key = UUID().uuidString
        let first = try await withDeadline { try await service.send("once", to: qaTarget, idempotencyKey: key) }
        let second = try await withDeadline { try await service.send("once", to: qaTarget, idempotencyKey: key) }
        XCTAssertEqual(first.runId, second.runId)
        let userRows = await server.transcriptTexts(sessionKey: qaTarget.sessionKey).filter { $0.hasPrefix("user:") }
        XCTAssertEqual(userRows, ["user: once"])
        await service.stop()
        await server.shutdown()
    }

    func testOuterSequenceGapRetiresConnection() async throws {
        let server = MockGatewayServer()
        let client = makeClient(server: server)
        await client.start()
        _ = try await waitForConnected(client)
        let initialCount = await server.connectionCount
        XCTAssertEqual(initialCount, 1)

        await server.emit(event: "test.event", payload: nil)        // seq 1
        await server.skipNextEventSequenceNumber()
        await server.emit(event: "test.event", payload: nil)        // seq 3: gap
        try await waitUntil("reconnect after gap") {
            let count = await server.connectionCount
            let state = await client.state
            return count >= 2 && state.isConnected
        }
        await client.stop()
        await server.shutdown()
    }

    // MARK: Assembler rules

    private func event(_ seq: Int, _ state: ChatEvent.State, delta: String? = nil, snapshot: String? = nil, replace: Bool? = nil, error: String? = nil) -> ChatEvent {
        let message: JSONValue? = snapshot.map {
            .object(["role": .string("assistant"), "content": .array([.object(["type": .string("text"), "text": .string($0)])])])
        }
        return ChatEvent(runId: "r1", sessionKey: "agent:main:main", seq: seq, state: state, message: message, deltaText: delta, replace: replace, errorMessage: error)
    }

    func testAssemblerAppliesSnapshotAppendReplaceAndDedup() {
        var assembler = ChatRunAssembler()
        assembler.apply(event(0, .status))
        XCTAssertEqual(assembler.runs["r1"]?.phase, .starting(nil))

        assembler.apply(event(1, .delta, delta: "lo", snapshot: "Hello"))   // snapshot already includes delta
        XCTAssertEqual(assembler.runs["r1"]?.text, "Hello")
        assembler.apply(event(3, .delta, delta: " wor"))                     // run seq may skip
        assembler.apply(event(3, .delta, delta: " wor"))                     // duplicate: ignored
        assembler.apply(event(2, .delta, delta: "STALE"))                    // older: ignored
        assembler.apply(event(4, .delta, delta: "ld"))
        XCTAssertEqual(assembler.runs["r1"]?.text, "Hello world")

        assembler.apply(event(5, .delta, delta: "Hi there", replace: true))
        XCTAssertEqual(assembler.runs["r1"]?.text, "Hi there")
        assembler.apply(event(6, .delta, delta: "", replace: true))          // empty replacement clears
        XCTAssertEqual(assembler.runs["r1"]?.text, "")

        assembler.apply(event(7, .final, snapshot: "Final answer"))
        XCTAssertEqual(assembler.runs["r1"]?.text, "Final answer")
        XCTAssertEqual(assembler.runs["r1"]?.phase, .final)
        XCTAssertNil(assembler.apply(event(8, .delta, delta: "late")), "nothing applies after a terminal event")
    }

    func testAssemblerErrorAndAbort() {
        var assembler = ChatRunAssembler()
        assembler.apply(event(1, .delta, delta: "Partial"))
        assembler.apply(event(2, .error, error: "rate limited"))
        XCTAssertEqual(assembler.runs["r1"]?.phase, .failed("rate limited"))
        XCTAssertEqual(assembler.runs["r1"]?.text, "Partial")

        var aborted = ChatRunAssembler()
        aborted.apply(event(1, .delta, delta: "Some"))
        aborted.apply(event(2, .aborted))
        XCTAssertEqual(aborted.runs["r1"]?.phase, .aborted(nil))
    }

    func testHistoryProjectionSkipsToolAndHiddenRows() throws {
        let json = """
        {"sessionKey":"agent:main:main","sessionId":"s1","messages":[
          {"role":"user","content":"Hi","timestamp":1737264000000,"__openclaw":{"id":"a","seq":1}},
          {"role":"assistant","content":[{"type":"text","text":"Hello "},{"type":"tool_use","name":"x"},{"type":"text","text":"there"}],"__openclaw":{"id":"b","seq":2}},
          {"role":"toolResult","content":"ignored","__openclaw":{"id":"c","seq":3}},
          {"role":"user","display":false,"__openclaw":{"id":"d","seq":4}},
          {"role":"assistant","content":[],"__openclaw":{"id":"e","seq":5}},
          {"__openclaw":{"id":"f","seq":6,"kind":"compaction"}}
        ],"hasMore":false}
        """
        let page = try JSONDecoder().decode(ChatHistoryPage.self, from: Data(json.utf8))
        let rows = page.displayMessages
        XCTAssertEqual(rows.map(\.role), [.user, .assistant, .system])
        XCTAssertEqual(rows[1].text, "Hello there")
        XCTAssertEqual(rows[0].timestamp, Date(timeIntervalSince1970: 1_737_264_000))
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "row ids are unique")
    }

    func testHistoryReportsInFlightRunUntilItFinishes() async throws {
        let server = MockGatewayServer(options: .init(replyChunkDelay: .milliseconds(40), replyWordsPerChunk: 1))
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        let events = await service.chatEvents()
        await service.start()
        try await withDeadline { try await service.open(qaTarget) }

        let ack = try await withDeadline { try await service.send("status?", to: qaTarget, idempotencyKey: UUID().uuidString) }
        let runId = try XCTUnwrap(ack.runId)

        // Mid-run (as after a reconnect): history names the live run and its text so far.
        let midRun = try await withDeadline { () -> ChatHistoryPage in
            for await event in events where event.runId == runId && event.state == .delta { break }
            return try await service.history(qaTarget)
        }
        XCTAssertEqual(midRun.inFlightRun?.runId, runId)
        XCTAssertEqual(midRun.liveRunIds, [runId])
        XCTAssertEqual(midRun.sessionInfo?.hasActiveRun, true)
        var assembler = ChatRunAssembler()
        assembler.adopt(try XCTUnwrap(midRun.inFlightRun), sessionKey: qaTarget.sessionKey)
        XCTAssertEqual(assembler.runs[runId]?.phase, .streaming)

        try await withDeadline {
            for await event in events where event.runId == runId && event.state.isTerminal { break }
        }
        let after = try await withDeadline { try await service.history(qaTarget) }
        XCTAssertNil(after.inFlightRun)
        XCTAssertEqual(after.liveRunIds, [], "a finished run is no longer live")

        await service.stop()
        await server.shutdown()
    }

    func testLiveRunIdsIsNilWhenTheGatewayDoesNotSay() {
        XCTAssertNil(ChatHistoryPage(sessionKey: "agent:qa:main", sessionId: nil, messages: []).liveRunIds)
        let onlyInFlight = ChatHistoryPage(
            sessionKey: "agent:qa:main", sessionId: nil, messages: [],
            inFlightRun: InFlightRun(runId: "r1", text: "partial")
        )
        XCTAssertEqual(onlyInFlight.liveRunIds, ["r1"])
        let idle = ChatHistoryPage(
            sessionKey: "agent:qa:main", sessionId: nil, messages: [],
            sessionInfo: ChatSessionInfo(hasActiveRun: false, activeRunIds: nil)
        )
        XCTAssertEqual(idle.liveRunIds, [])
    }
}
