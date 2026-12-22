import XCTest
@testable import InhoBotCore

final class AgentCatalogTests: XCTestCase {
    func testHerNineChatsInOrder() {
        XCTAssertEqual(AgentCatalog.entries.map(\.id), ["main", "content", "qa", "collab", "sales", "nbtx", "books", "digital-pr", "seo-strategist"])
        XCTAssertEqual(AgentCatalog.entries.map(\.displayName),
                       ["Chief of Staff", "Content", "Tech", "Collab", "Sales", "NBTX", "Books", "Digital PR", "SEO Strategist"])
        XCTAssertEqual(Set(AgentCatalog.entries.map(\.id)).count, AgentCatalog.entries.count)
    }

    func testSupportIsNoChatButStillHandlesTheInbox() {
        XCTAssertNil(AgentCatalog.entries.first { $0.id == "support" })
        XCTAssertEqual(AgentCatalog.entry(for: "support"), AgentCatalog.support)
        XCTAssertEqual(SessionKeys.app(agentId: "support"), "agent:support:direct:inhobot-phone")
        let roster = try? JSONDecoder().decode(AgentsListResult.self, from: Data(#"{"defaultId": "main", "mainKey": "main", "scope": "per-sender", "agents": [{"id": "main"}, {"id": "support"}]}"#.utf8))
        XCTAssertFalse(AgentListItem.merge(roster: roster).contains { $0.agentId == "support" })
        XCTAssertEqual(AgentListItem.merge(catalog: [AgentCatalog.support], roster: roster).first?.sessionKey,
                       "agent:support:direct:inhobot-phone")
    }

    func testNewChatsUseTheAppSessionAndShowAsMissingWhenTheGatewayLacksThem() throws {
        let json = #"{"defaultId": "main", "mainKey": "main", "scope": "per-sender", "agents": [{"id": "main"}, {"id": "sales"}, {"id": "digital-pr"}]}"#
        let roster = try JSONDecoder().decode(AgentsListResult.self, from: Data(json.utf8))
        let items = AgentListItem.merge(roster: roster)
        XCTAssertEqual(items.count, 9)
        let sales = try XCTUnwrap(items.first { $0.agentId == "sales" })
        XCTAssertTrue(sales.available)
        XCTAssertEqual(sales.sessionKey, "agent:sales:direct:inhobot-phone")
        XCTAssertEqual(items.first { $0.agentId == "digital-pr" }?.sessionKey, "agent:digital-pr:direct:inhobot-phone")
        let books = try XCTUnwrap(items.first { $0.agentId == "books" })
        XCTAssertFalse(books.available)
        XCTAssertNil(books.sessionKey)
    }
}
