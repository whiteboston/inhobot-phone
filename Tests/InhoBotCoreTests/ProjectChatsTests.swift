import Foundation
import XCTest
@testable import InhoBotCore

final class ProjectChatsTests: XCTestCase {
    let substack = ProjectChats.samples[0]

    func testTheProjectLineGoesOutAndIsHiddenAgain() {
        let sent = ProjectChats.outgoing("Outline Monday's article", project: substack)
        XCTAssertTrue(sent.hasPrefix("[Project: Substack. Its brief and decisions are in ~/Drop/Projects/Substack/PROJECT.md"))
        XCTAssertTrue(sent.hasSuffix("]\nOutline Monday's article"))
        XCTAssertEqual(ProjectChats.shownText(sent), "Outline Monday's article")
        // Their own words that only look like it stay as they are.
        XCTAssertEqual(ProjectChats.shownText("[Project: idea]\nhello"), "[Project: idea]\nhello")
        XCTAssertEqual(ProjectChats.shownText("plain"), "plain")
        // Files for them go in the project folder, and older messages still hide their line.
        XCTAssertTrue(sent.contains("Any file for them to read goes in ~/Drop/Projects/Substack/"))
        let older = "[Project: Substack. Its brief and decisions are in ~/Drop/Projects/Substack/PROJECT.md: read it first, "
            + "keep to this project, and add anything the owner decides there.]\nHi"
        XCTAssertEqual(ProjectChats.shownText(older), "Hi")
    }

    func testListItemsAreTheirOwnChatWithTheirAgent() {
        let item = ProjectChats.listItem(substack, available: true)
        XCTAssertEqual(item.id, "project:substack")
        XCTAssertEqual(item.agentId, "content")
        XCTAssertEqual(item.sessionKey, "agent:content:direct:inhobot-phone-project-substack")
        XCTAssertEqual(item.outgoing("hi"), ProjectChats.outgoing("hi", project: substack))
        let content = AgentListItem(agentId: "content", displayName: "Content", symbolName: "x", subtitle: "",
                                    sessionKey: "agent:content:direct:inhobot-phone", available: true, degraded: false)
        XCTAssertEqual(content.id, "content")
        XCTAssertEqual(content.outgoing("hi"), "hi")
        XCTAssertNotEqual(content, item)
    }

    func testTheBoardsListDecodes() throws {
        let json = """
        {"projects": [{"id": "nbtx-newsletter", "name": "NBTX Newsletter", "agent": "nbtx", "folder": "Projects/NBTX-Newsletter",
          "created_at": 1800000000, "agent_name": "NBTX", "session_key": "agent:nbtx:direct:inhobot-phone-project-nbtx-newsletter"}],
         "agents": [{"id": "nbtx", "name": "NBTX"}]}
        """
        let list = try JSONDecoder().decode(ProjectsList.self, from: Data(json.utf8))
        XCTAssertEqual(list.projects, [ProjectChats.samples[1]])
        XCTAssertEqual(list.agents, [ProjectAgent(id: "nbtx", name: "NBTX")])
    }

    func testHerMessageInHistoryShowsWithoutTheLine() throws {
        let row: JSONValue = .object([
            "role": .string("user"),
            "content": .string(ProjectChats.outgoing("Is the intro too long?", project: substack)),
        ])
        let message = try XCTUnwrap(ChatMessage(transcriptRow: row, fallbackIndex: 0))
        XCTAssertEqual(message.text, "Is the intro too long?")
    }
}

final class DayWorkTests: XCTestCase {
    func testPostsAndBlogsDecodeAndCountInTheDay() throws {
        let json = """
        {"date": "2026-12-21", "items": [{"id": "a", "what": "x", "agent": "qa", "state": "checked", "detail": ""}], "channels": [],
         "posts": [{"id": "post:whiteboston/08:00", "brand": "whiteboston", "time": "08:00", "state": "checked", "detail": "Posted"},
                   {"id": "post:jl/15:00", "brand": "jl", "time": "15:00", "state": "missed", "detail": "Late: not posted yet"}],
         "blogs": [{"id": "blog:site-a", "brand": "site-a", "time": null, "state": "pending", "detail": "Not written yet"}]}
        """
        let day = try JSONDecoder().decode(BoardDigest.self, from: Data(json.utf8))
        XCTAssertEqual(day.posts?.map(\.name), ["WhiteBoston", "Jamie Lane"])
        XCTAssertEqual(day.posts?.map(\.timeLabel), ["8:00 AM", "3:00 PM"])
        XCTAssertEqual(day.blogs?.first?.name, "Site A")
        XCTAssertNil(day.blogs?.first?.timeLabel)
        let totals = DayDigestPresentation.totals(day)
        XCTAssertEqual([totals.done, totals.missed, totals.pending], [2, 1, 1])
        // Late posts are not sent to Tech as checklist misses.
        XCTAssertTrue(DayDigestPresentation.totalsMissed(day).isEmpty)
        // An older Mac without the lists still decodes.
        let old = try JSONDecoder().decode(BoardDigest.self, from: Data(#"{"date": "2026-12-20", "items": [], "channels": []}"#.utf8))
        XCTAssertNil(old.posts)
    }
}

final class AskPostTests: XCTestCase {
    func testAnAskCarriesItsPost() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"id": "ask-0123456789ab", "agent": "content", "title": "Post the Touches race video tonight at 7?", "body": "",
         "options": ["Post it", "Skip"], "version": 1, "post": "2026-12-21/touches/19:00"}
        """.utf8))
        XCTAssertEqual(AgentAsk(json: json)?.post, "2026-12-21/touches/19:00")
        let plain = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"id": "ask-0123456789ab", "agent": "content", "title": "Q?", "options": ["Yes"], "version": 1, "post": null}
        """.utf8))
        XCTAssertNil(AgentAsk(json: plain)?.post)
    }
}
