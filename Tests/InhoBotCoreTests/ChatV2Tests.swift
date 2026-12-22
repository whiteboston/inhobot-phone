import Foundation
import XCTest
@testable import InhoBotCore

/// Chat v2: reply to a message, photos, stop, and agent questions.
final class ChatV2Tests: XCTestCase {
    // MARK: Wire shapes

    func testSendParamsCarryReplyAndPhotosOnlyWhenSet() throws {
        let plain = try WireCoding.jsonValue(from: ChatSendParams(sessionKey: "k", agentId: "qa", message: "hi", idempotencyKey: "i1"))
        XCTAssertNil(plain["replyToId"], "the closed schema gets no nulls")
        XCTAssertNil(plain["attachments"])

        let photo = ChatAttachment.jpeg(Data([0xFF, 0xD8, 0xFF]), fileName: "photo.jpg", width: 10, height: 20)
        let full = try WireCoding.jsonValue(from: ChatSendParams(sessionKey: "k", agentId: "qa", message: "look", idempotencyKey: "i2",
                                                                 replyToId: "row-1", attachments: [photo]))
        XCTAssertEqual(full["replyToId"]?.stringValue, "row-1")
        let sent = full["attachments"]?.arrayValue?.first
        XCTAssertEqual(sent?["type"]?.stringValue, "image")
        XCTAssertEqual(sent?["mimeType"]?.stringValue, "image/jpeg")
        XCTAssertEqual(sent?["content"]?.stringValue, "/9j/")
        XCTAssertEqual(sent?["sizeBytes"]?.int64Value, 3)
    }

    func testHistoryRowsKeepTranscriptIdQuoteAndPhotos() {
        let row: JSONValue = .object([
            "role": .string("user"),
            "content": .array([
                .object(["type": .string("text"), "text": .string("Approve")]),
                .object(["type": .string("image"), "mimeType": .string("image/jpeg")]),
            ]),
            "replyToPreview": .object(["text": .string("Post the reply now?"), "senderLabel": .string("Content")]),
            "__openclaw": .object(["id": .string("abc"), "seq": .int(4)]),
        ])
        let message = ChatMessage(transcriptRow: row, fallbackIndex: 0)
        XCTAssertEqual(message?.transcriptId, "abc")
        XCTAssertEqual(message?.replyPreview, .init(text: "Post the reply now?", senderLabel: "Content"))
        XCTAssertEqual(message?.imageCount, 1)

        let photoOnly: JSONValue = .object([
            "role": .string("user"),
            "content": .array([.object(["type": .string("image")])]),
            "__openclaw": .object(["id": .string("p1"), "seq": .int(5)]),
        ])
        XCTAssertEqual(ChatMessage(transcriptRow: photoOnly, fallbackIndex: 1)?.imageCount, 1, "a photo-only message still shows")
    }

    func testQuestionRecordDecodesAndAnswersByValueOrLabel() throws {
        let json = """
        {"id": "q1", "message": "One thing first", "status": "pending", "createdAtMs": 1, "expiresAtMs": 900001,
         "agentId": "content", "sessionKey": "agent:content:direct:inhobot-phone", "runId": "r1",
         "questions": [{"id": "decision", "header": "Reply", "question": "Post it?", "isOther": true,
           "options": [{"label": "Approve", "recommended": true}, {"label": "Skip it", "value": "skip"}]}]}
        """
        let question = try JSONDecoder().decode(AgentQuestion.self, from: Data(json.utf8))
        XCTAssertTrue(question.isPending)
        XCTAssertTrue(question.answersWithOneTap)
        XCTAssertEqual(question.questions[0].options.map(\.answerValue), ["Approve", "skip"])
        XCTAssertEqual(question.expiresAt, Date(timeIntervalSince1970: 900.001))

        let answer = try WireCoding.jsonValue(from: QuestionAnswerParams(id: "q1", answers: ["decision": ["Approve"]], resolvedBy: "InhoBot iPhone"))
        XCTAssertEqual(answer["answers"]?["answers"]?["decision"]?.arrayValue?.first?.stringValue, "Approve")
        let skip = try WireCoding.jsonValue(from: QuestionCancelParams(id: "q1"))
        XCTAssertEqual(skip["cancel"]?.boolValue, true)
        XCTAssertNil(skip["answers"])
    }

    func testAbortParamsNameTheRunAndSayItWasHer() throws {
        let params = try WireCoding.jsonValue(from: ChatAbortParams(sessionKey: "k", agentId: "qa", runId: "r1"))
        XCTAssertEqual(params["runId"]?.stringValue, "r1")
        XCTAssertEqual(params["userInitiated"]?.boolValue, true)
    }

    // MARK: Against the mock Gateway

    private func connectedService(_ options: MockGatewayServer.Options = .init(replyChunkDelay: .milliseconds(5)))
        async throws -> (MockGatewayServer, GatewayChatService, ChatTarget) {
        let server = MockGatewayServer(options: options)
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()
        _ = try await waitForConnected(client)
        let target = ChatTarget(agentId: "content", sessionKey: SessionKeys.app(agentId: "content"))
        try await withDeadline { try await service.open(target) }
        return (server, service, target)
    }

    func testReplyToAMessageAndSendAPhoto() async throws {
        let (server, service, target) = try await connectedService()
        _ = try await withDeadline { try await service.send("first", to: target, idempotencyKey: "s1") }
        try await waitUntil("agent replied") {
            ((try? await service.history(target).displayMessages) ?? []).contains { $0.role == .assistant }
        }
        let agentMessage = try await service.history(target).displayMessages.last { $0.role == .assistant }
        let replyTo = try XCTUnwrap(agentMessage?.transcriptId)

        let photo = ChatAttachment.jpeg(Data(repeating: 7, count: 64), fileName: "photo.jpg")
        _ = try await withDeadline {
            try await service.send("Approve", to: target, idempotencyKey: "s2", replyToId: replyTo, attachments: [photo])
        }
        let sent = await server.requests(named: "chat.send").last
        XCTAssertEqual(sent?.params?["replyToId"]?.stringValue, replyTo)
        XCTAssertEqual(sent?.params?["attachments"]?.arrayValue?.count, 1)

        let mine = try await service.history(target).displayMessages.last { $0.role == .user }
        XCTAssertEqual(mine?.text, "Approve")
        XCTAssertEqual(mine?.imageCount, 1)
        XCTAssertNotNil(mine?.replyPreview, "history shows what it replied to")

        await service.stop()
        await server.shutdown()
    }

    func testStopEndsTheRunAsAborted() async throws {
        let (server, service, target) = try await connectedService(.init(replyChunkDelay: .milliseconds(200), replyWordsPerChunk: 1))
        let events = Collector<ChatEvent>()
        let stream = await service.chatEvents()
        let listener = Task { for await event in stream { await events.append(event) } }

        let ack = try await withDeadline { try await service.send("write me something long", to: target, idempotencyKey: "s1") }
        try await waitUntil("streaming") { await events.values.contains { $0.state == .delta } }
        try await withDeadline { try await service.abort(target, runId: ack.runId) }
        try await waitUntil("aborted") { await events.values.contains { $0.state == .aborted && $0.runId == ack.runId } }
        let abort = await server.requests(named: "chat.abort").first
        XCTAssertEqual(abort?.params?["runId"]?.stringValue, ack.runId)
        XCTAssertEqual(abort?.params?["userInitiated"]?.boolValue, true)

        listener.cancel()
        await service.stop()
        await server.shutdown()
    }

    func testAgentQuestionIsShownAnsweredAndTheRunGoesOn() async throws {
        let (server, service, target) = try await connectedService()
        let questionEvents = Collector<QuestionEvent>()
        let chatEvents = Collector<ChatEvent>()
        let qStream = await service.questionEvents()
        let cStream = await service.chatEvents()
        let qListener = Task { for await event in qStream { await questionEvents.append(event) } }
        let cListener = Task { for await event in cStream { await chatEvents.append(event) } }

        _ = try await withDeadline { try await service.send("Draft it, then ask me before posting", to: target, idempotencyKey: "s1") }
        try await waitUntil("question asked") {
            await questionEvents.values.contains { if case .requested = $0 { return true }; return false }
        }
        let pending = try await withDeadline { try await service.pendingQuestions() }
        XCTAssertEqual(pending.count, 1)
        let question = try XCTUnwrap(pending.first)
        XCTAssertEqual(question.sessionKey, target.sessionKey)

        // An unknown option is refused; a listed one goes through.
        do {
            try await service.answer(questionId: question.id, answers: ["nope": []])
            XCTFail("expected a refusal")
        } catch {}
        try await withDeadline { try await service.answer(questionId: question.id, answers: ["decision": ["Approve"]]) }
        try await waitUntil("resolved event") {
            await questionEvents.values.contains { if case .resolved(let r) = $0 { return r.status == "answered" }; return false }
        }
        try await waitUntil("run finished") { await chatEvents.values.contains { $0.state == .final } }
        let reply = try await service.history(target).displayMessages.last { $0.role == .assistant }
        XCTAssertTrue(reply?.text.contains("going with “Approve”") ?? false)
        let left = try await service.pendingQuestions()
        XCTAssertTrue(left.isEmpty)

        qListener.cancel()
        cListener.cancel()
        await service.stop()
        await server.shutdown()
    }

    func testSkippingAQuestionLetsTheAgentMoveOn() async throws {
        let (server, service, target) = try await connectedService()
        _ = try await withDeadline { try await service.send("ask me first", to: target, idempotencyKey: "s1") }
        try await waitUntil("question asked") { ((try? await service.pendingQuestions()) ?? []).count == 1 }
        let question = try await service.pendingQuestions()[0]
        try await withDeadline { try await service.skip(questionId: question.id) }
        try await waitUntil("agent moved on") {
            ((try? await service.history(target).displayMessages) ?? []).contains { $0.text.contains("leave it for now") }
        }
        await service.stop()
        await server.shutdown()
    }
}
