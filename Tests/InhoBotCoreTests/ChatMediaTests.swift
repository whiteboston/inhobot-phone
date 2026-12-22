import Foundation
import XCTest
@testable import InhoBotCore

/// Pictures agents send show in the bubble; files open in Quick Look; raw MEDIA: lines are hidden.
final class ChatMediaTests: XCTestCase {
    private let attachmentId = "00000000-0000-4000-8000-000000000001"
    private let route = "/api/chat/media/outgoing/agent%3Acontent%3Adirect%3Ainhobot-phone/00000000-0000-4000-8000-000000000001/full"

    /// The Content chat's contact-sheet reply as `chat.history` hands it over (text shortened), seq 18.
    private func contactSheetRow(text: String = "Here's the Sample Shoot contact sheet.") -> JSONValue {
        .object([
            "role": .string("assistant"),
            "content": .array([
                .object(["type": .string("text"), "text": .string(text)]),
                .object(["type": .string("image"), "artifactId": .string("artifact_managed_image_" + attachmentId),
                         "url": .string(route), "openUrl": .string(route), "alt": .string("Sample contact sheet"),
                         "mimeType": .string("image/jpeg"), "width": .int(2048), "height": .int(984), "sizeBytes": .int(193_428)]),
            ]),
            "timestamp": .int(1_797_695_877_366),
            "__openclaw": .object(["id": .string("00000000-0000-4000-8000-000000000002"), "seq": .int(18),
                                   "runId": .string("00000000-0000-4000-8000-000000000003")]),
        ])
    }

    func testContactSheetRowKeepsThePicture() throws {
        let message = try XCTUnwrap(ChatMessage(transcriptRow: contactSheetRow(), fallbackIndex: 0))
        XCTAssertEqual(message.imageCount, 1)
        let picture = try XCTUnwrap(message.media.first)
        XCTAssertEqual(message.media.count, 1)
        XCTAssertEqual(picture.kind, .image)
        XCTAssertEqual(picture.artifactId, "artifact_managed_image_" + attachmentId)
        XCTAssertEqual(picture.sessionKey, "agent:content:direct:inhobot-phone")
        XCTAssertEqual(picture.attachmentId, attachmentId)
        XCTAssertEqual(picture.path, route)
        XCTAssertEqual(picture.width, 2048)
        XCTAssertEqual(picture.height, 984)
        XCTAssertEqual(picture.aspectRatio ?? 0, 2048.0 / 984.0, accuracy: 0.0001)
        XCTAssertEqual(picture.fileName, "Sample contact sheet.jpg")
    }

    func testPictureOnlyReplyIsKept() throws {
        var row = contactSheetRow()
        if case .object(var object) = row, case .array(let blocks) = object["content"] {
            object["content"] = .array(Array(blocks.dropFirst()))
            row = .object(object)
        }
        let message = try XCTUnwrap(ChatMessage(transcriptRow: row, fallbackIndex: 0))
        XCTAssertEqual(message.text, "")
        XCTAssertEqual(message.media.count, 1)
    }

    func testFilesVideosAndBadBlocks() {
        let pdf = ChatMedia.parse(block: .object(["type": .string("attachment"), "attachment": .object([
            "artifactId": .string("artifact_managed_media_" + attachmentId), "url": .string(route), "kind": .string("document"),
            "label": .string("Shot list.pdf"), "mimeType": .string("application/pdf"), "sizeBytes": .int(88_204)])]))
        XCTAssertEqual(pdf?.kind, .document)
        XCTAssertEqual(pdf?.fileName, "Shot list.pdf")
        XCTAssertEqual(pdf?.sizeBytes, 88_204)

        let video = ChatMedia.parse(block: .object(["type": .string("video"), "url": .string(route),
                                                    "fileName": .string("reel"), "mimeType": .string("video/mp4")]))
        XCTAssertEqual(video?.kind, .video)
        XCTAssertEqual(video?.artifactId, "artifact_managed_media_" + attachmentId, "derived like the Gateway does")
        XCTAssertEqual(video?.fileName, "reel.mp4")

        // An artifact that names another attachment, or the wrong family, is not trusted.
        XCTAssertNil(ChatMedia.parse(block: .object(["type": .string("image"), "url": .string(route),
                                                     "artifactId": .string("artifact_managed_image_9" + attachmentId.dropFirst())])))
        XCTAssertNil(ChatMedia.parse(block: .object(["type": .string("image"), "url": .string(route),
                                                     "artifactId": .string("artifact_managed_media_" + attachmentId)])))
        // Not a Gateway route: inline bytes, other sites, other routes.
        XCTAssertNil(ChatMedia.parse(block: .object(["type": .string("image"), "data": .string("AAAA"), "mimeType": .string("image/png")])))
        XCTAssertNil(ChatMedia.parse(block: .object(["type": .string("image"), "url": .string("https://example.com" + route)])))
        XCTAssertNil(ChatMedia.parse(block: .object(["type": .string("image"), "url": .string(route.replacingOccurrences(of: "/full", with: "/thumbnail"))])))
        XCTAssertNil(ChatMedia.parse(block: .object(["type": .string("text"), "text": .string(route)])))
    }

    func testRouteIgnoresTheTicket() throws {
        let parsed = try XCTUnwrap(ChatMedia.route(route + "?mediaTicket=conn%2Fabc"))
        XCTAssertEqual(parsed.sessionKey, "agent:content:direct:inhobot-phone")
        XCTAssertEqual(parsed.attachmentId, attachmentId)
        XCTAssertNil(ChatMedia.route("/api/chat/media/outgoing/x/not-a-uuid/full"))
    }

    func testGatewayAddressKeepsEncodingAndTicket() {
        let ticketed = route + "?mediaTicket=mock-conn-1%2Fabc_DEF-123"
        XCTAssertEqual(ChatMedia.httpURL(path: ticketed, gateway: URL(string: "wss://studio.tail1234.ts.net")!)?.absoluteString,
                       "https://studio.tail1234.ts.net" + ticketed)
        XCTAssertEqual(ChatMedia.httpURL(path: route, gateway: URL(string: "ws://127.0.0.1:18789")!)?.absoluteString,
                       "http://127.0.0.1:18789" + route)
        XCTAssertEqual(ChatMedia.httpURL(path: route, gateway: URL(string: "wss://host.example:8443/gateway/")!)?.absoluteString,
                       "https://host.example:8443/gateway" + route)
        XCTAssertNil(ChatMedia.httpURL(path: "https://elsewhere.example" + route, gateway: URL(string: "wss://h.ts.net")!))
        XCTAssertNil(ChatMedia.httpURL(path: route, gateway: URL(string: "https://h.ts.net")!))
    }

    func testMediaLinesAreHidden() throws {
        // Seq 16's shape: the directive on its own line between paragraphs.
        let text = "Rendered all four frames.\n\nMEDIA:/Users/you/drafts/sample/CONTACT-SHEET.png\n\nTell me which one to animate."
        XCTAssertEqual(ChatMessage.hidingMediaLines(text), "Rendered all four frames.\n\nTell me which one to animate.")
        XCTAssertEqual(ChatMessage.hidingMediaLines("  MEDIA: ./out.png"), "")
        let untouched = "Lines that start with MEDIA: are directives.\nMEDIA:"
        XCTAssertEqual(ChatMessage.hidingMediaLines(untouched), untouched)

        let row: JSONValue = .object(["role": .string("assistant"),
                                      "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                                      "__openclaw": .object(["id": .string("23dc7031"), "seq": .int(16)])])
        XCTAssertEqual(ChatMessage(transcriptRow: row, fallbackIndex: 0)?.text, "Rendered all four frames.\n\nTell me which one to animate.")
        // A reply that was only the directive has nothing to show.
        let bare: JSONValue = .object(["role": .string("assistant"),
                                       "content": .array([.object(["type": .string("text"), "text": .string("MEDIA:/tmp/a.png")])])])
        XCTAssertNil(ChatMessage(transcriptRow: bare, fallbackIndex: 0))
        // Their own messages are shown as the owner typed them.
        let mine: JSONValue = .object(["role": .string("user"), "content": .string("MEDIA:/tmp/a.png")])
        XCTAssertEqual(ChatMessage(transcriptRow: mine, fallbackIndex: 0)?.text, "MEDIA:/tmp/a.png")
    }

    func testCombinedReplyKeepsPicturesFromEarlierSteps() throws {
        let runId = "run-1"
        func row(_ seq: Int, _ text: String, media: [JSONValue] = []) -> JSONValue {
            .object(["role": .string("assistant"),
                     "content": .array([.object(["type": .string("text"), "text": .string(text)])] + media),
                     "__openclaw": .object(["id": .string("t\(seq)"), "seq": .int(Int64(seq)), "runId": .string(runId)])])
        }
        let blocks = MockGatewayServer.mockMediaBlocks(sessionKey: "agent:content:direct:inhobot-phone")
        let page = ChatHistoryPage(sessionKey: nil, sessionId: nil, messages: [
            row(1, "Rendering.\nMEDIA:/tmp/sheet.png", media: Array(blocks.prefix(1))),
            row(2, "Another frame.", media: Array(blocks.dropFirst())),
            row(3, "Here they are."),
        ])
        let messages = page.displayMessages
        XCTAssertEqual(messages.count, 1)
        let reply = try XCTUnwrap(messages.first)
        XCTAssertEqual(reply.text, "Here they are.")
        XCTAssertEqual(reply.steps, ["Rendering.", "Another frame."])
        XCTAssertEqual(reply.media.map(\.kind), [.image, .image, .document])
        XCTAssertEqual(reply.imageCount, 2)
    }

    func testOldGroupThreadsStillDecode() throws {
        let json = #"{"id":"e1","speaker":"main","text":"Hi","at":0}"#
        let entry = try JSONDecoder().decode(GroupEntry.self, from: Data(json.utf8))
        XCTAssertNil(entry.media)
        let withMedia = GroupEntry(speaker: "content", text: "", media: [try XCTUnwrap(ChatMedia.parse(block: contactSheetRow()["content"]!.arrayValue![1]))])
        let round = try JSONDecoder().decode(GroupEntry.self, from: JSONEncoder().encode(withMedia))
        XCTAssertEqual(round.media?.first?.attachmentId, attachmentId)
        XCTAssertNotNil(GroupThread.reply(in: [ChatMessage(id: "m", role: .assistant, text: "", media: round.media ?? [])], after: nil),
                        "a picture-only reply counts as a reply")
    }

    /// Opt-in check against a real Gateway on this Mac: `INHOBOT_LIVE_MEDIA_PATH` is the `url` an
    /// `artifacts.download` call returned (it holds a 5-minute ticket). Skipped otherwise.
    func testLiveGatewayServesTheTicketedAddress() async throws {
        guard let path = ProcessInfo.processInfo.environment["INHOBOT_LIVE_MEDIA_PATH"], !path.isEmpty else {
            throw XCTSkip("set INHOBOT_LIVE_MEDIA_PATH to check a real Gateway")
        }
        let gateway = URL(string: ProcessInfo.processInfo.environment["INHOBOT_LIVE_GATEWAY"] ?? "ws://127.0.0.1:18789")!
        let url = try XCTUnwrap(ChatMedia.httpURL(path: path, gateway: gateway))
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(response.mimeType?.hasPrefix("image/") == true)
        XCTAssertGreaterThan(data.count, 1000)
        let plain = try XCTUnwrap(ChatMedia.httpURL(path: path.components(separatedBy: "?")[0], gateway: gateway))
        let (_, refused) = try await URLSession(configuration: .ephemeral).data(from: plain)
        XCTAssertEqual((refused as? HTTPURLResponse)?.statusCode, 401, "without a ticket a loopback request is refused")
    }

    // MARK: Against the mock Gateway

    func testTicketedAddressFromArtifactsDownload() async throws {
        let sessionKey = SessionKeys.app(agentId: "content")
        let server = MockGatewayServer(options: .init(seedTranscripts: [sessionKey: [(role: "assistant+media", text: "Two pictures.")]]))
        let client = makeClient(server: server)
        let service = GatewayChatService(client: client)
        await service.start()
        _ = try await waitForConnected(client)
        let page = try await withDeadline { try await service.history(ChatTarget(agentId: "content", sessionKey: sessionKey)) }
        let media = try XCTUnwrap(page.displayMessages.last?.media)
        XCTAssertEqual(media.map(\.kind), [.image, .image, .document])

        let urls = try await withDeadline { try await service.mediaURLs(for: media[0]) }
        XCTAssertEqual(urls.count, 2)
        XCTAssertEqual(urls[0].scheme, "https")
        XCTAssertEqual(urls[0].host, "gateway.mock.invalid")
        XCTAssertEqual(URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.percentEncodedPath, media[0].path)
        XCTAssertNotNil(URLComponents(url: urls[0], resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "mediaTicket" })
        XCTAssertNil(urls[1].query, "the fallback is the plain route")

        // Something the transcript doesn't list is refused.
        var stranger = media[0]
        stranger.artifactId = "artifact_managed_image_" + attachmentId
        stranger.attachmentId = attachmentId
        let unknown = stranger
        do {
            _ = try await withDeadline { try await service.mediaURLs(for: unknown) }
            XCTFail("expected a refusal")
        } catch {}
        await service.stop()
    }
}
