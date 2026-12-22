import XCTest
@testable import InhoBotCore

final class ChatListAndReportsTests: XCTestCase {
    private let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)
    private var chats: [ChatListEntry] {
        [ChatListEntry(id: "group", at: late), ChatListEntry(id: "main", at: early), ChatListEntry(id: "qa", unread: true, at: early),
         ChatListEntry(id: "books"), ChatListEntry(id: "project:substack", isProject: true, at: late), ChatListEntry(id: "sales", available: false)]
    }

    func testPinnedChatsStayOnTopInHerOrder() {
        XCTAssertEqual(ChatListRules.order(chats, prefs: ChatListPrefs(), filter: .all),
                       ["qa", "group", "project:substack", "main", "books", "sales"])
        var prefs = ChatListPrefs()
        prefs.setPinned("books", true)
        prefs.setPinned("main", true)
        XCTAssertEqual(ChatListRules.order(chats, prefs: prefs, filter: .all),
                       ["books", "main", "qa", "group", "project:substack", "sales"])
        prefs.setPinned("books", false)
        XCTAssertEqual(prefs.pinned, ["main"])
    }

    func testHiddenChatsShowOnlyUnderHidden() {
        var prefs = ChatListPrefs()
        prefs.setPinned("qa", true)
        prefs.setHidden("qa", true)
        XCTAssertFalse(prefs.isPinned("qa"), "hiding unpins")
        XCTAssertFalse(ChatListRules.order(chats, prefs: prefs, filter: .all).contains("qa"))
        XCTAssertEqual(ChatListRules.order(chats, prefs: prefs, filter: .hidden), ["qa"])
        XCTAssertEqual(ChatListRules.order(chats, prefs: prefs, filter: .unread), [])
        let asking = [ChatListEntry(id: "qa", asking: true)]
        XCTAssertEqual(ChatListRules.order(asking, prefs: prefs, filter: .all), ["qa"], "a question to them is never hidden")
        prefs.setPinned("qa", true)
        XCTAssertFalse(prefs.isHidden("qa"), "pinning shows it again")
        XCTAssertEqual(ChatListRules.order(chats, prefs: ChatListPrefs(), filter: .projects), ["project:substack"])
        XCTAssertEqual(ChatListRules.order(chats, prefs: ChatListPrefs(), filter: .unread), ["qa"])
    }

    func testEveryChatHasAFilesFolder() {
        // The Mac's reply_files_mcp.py CHAT_FOLDERS.
        XCTAssertEqual(AgentListItem.merge(roster: nil).map(\.filesFolder),
                       ["Chief-of-Staff", "Content", "Tech", "Collab", "Sales", "NBTX", "Books", "Digital-PR", "SEO-Strategist"].map { "Chats/" + $0 })
        let substack = ProjectInfo(id: "substack", name: "Substack", agent: "content", agentName: "Content", folder: "Projects/Substack",
                                   sessionKey: "agent:content:direct:inhobot-phone-project-substack")
        XCTAssertEqual(ProjectChats.listItem(substack, available: true).filesFolder, "Projects/Substack")
    }

    func testAWarningShowsOnTheDigestAndLatePostsSayWhoTheyWaitFor() {
        let digest = BoardDigest(date: "2026-12-21", today: "2026-12-21", items: [], channels: [
            DigestChannel(channel: "qa", agent: "qa", rows: [DigestRow(label: "Waiting", value: "0 PRs"), DigestRow(label: "Blocked", value: "Site C #12", warn: true)])])
        let tech = DayDigestPresentation.agents(digest)
        XCTAssertEqual(tech.first?.doneRows.map(\.label), ["Blocked"], "a warning is never left out")
        XCTAssertEqual(tech.first?.allGood, false)
        XCTAssertTrue(DayWorkItem(id: "a", brand: "touches", state: .missed, detail: "Late: still needs your OK").waitsForHer)
        XCTAssertFalse(DayWorkItem(id: "b", brand: "touches", state: .missed, detail: "Late: not posted yet").waitsForHer)
        XCTAssertTrue(DayDigestPresentation.techMessage(problem: "Touches post at 8:00 AM is late", detail: "Failed to post", date: "2026-12-21").contains("Don't post"))
    }

    func testTechPicksErrorsUpByItself() throws {
        let json = #"{"reports": [], "problems": [], "tech": {"check:guard": {"status": "working", "note": "", "at": "x"}, "row:sales/Issues": {"status": "needs_owner", "note": "Pick one.", "at": "x"}}}"#
        let posts = try JSONDecoder().decode(AgentPosts.self, from: Data(json.utf8))
        XCTAssertEqual(posts.tech?["check:guard"]?.line, "Tech is on it")
        XCTAssertEqual(posts.tech?["row:sales/Issues"]?.line, "Tech needs you: Pick one.")
        XCTAssertEqual(posts.tech?.values.filter(\.needsHer).count, 1)
        XCTAssertNil(try JSONDecoder().decode(AgentPosts.self, from: Data(#"{"reports": [], "problems": []}"#.utf8)).tech)
    }

    func testLeadsDecodeAndTheirButtonsWork() throws {
        // Exactly what the board's leads.py sends.
        let json = #"{"id": "0123456789abcdef01234569", "at": "2026-12-21T15:00:00.000Z", "sponsor": true, "business": "Sample Toy Shop", "name": "Pat Lee", "email": "pat+news@toyshop.example", "phone": "", "wants": "a sponsor spot", "message": "Hi", "from_app": true, "flag": "", "text": "", "emailed_at": "", "title": "Sample Toy Shop wants a sponsor spot"}"#
        let sponsor = try JSONDecoder().decode(BoardLead.self, from: Data(json.utf8))
        XCTAssertNotNil(sponsor.date)
        XCTAssertNil(sponsor.callURL)
        XCTAssertNil(sponsor.textURL)
        XCTAssertNil(sponsor.phoneNote, "an older board doesn't say")
        XCTAssertEqual(BoardLead.sample[0].phoneNote?.contains("listing"), true)
        XCTAssertNil(BoardLead.sample[1].phoneNote)
        XCTAssertEqual(sponsor.emailURL?.absoluteString, "mailto:pat%2Bnews@toyshop.example?subject=Your%20sponsor%20request%20on%20NBTX%20Guide")
        let offer = BoardLead.sample[1]
        XCTAssertEqual(offer.callURL?.absoluteString, "tel:5555550142")
        XCTAssertEqual(offer.textURL?.absoluteString.hasPrefix("sms:5555550142&body=Hi%20Sam%2C%20it%27s"), true)
        XCTAssertNotNil(offer.emailedDate)
    }

    func testPitchPlannerAndTouchesHaveTheirOwnDigestSections() {
        // Products, not agents: no chat.
        let digest = BoardDigest(date: "2026-12-21", items: [], channels: [
            DigestChannel(channel: "touches", agent: "touches", rows: [DigestRow(label: "New installs", value: "5 yesterday")]),
            DigestChannel(channel: "pitch-planner", agent: "pitch-planner", rows: [DigestRow(label: "MRR", value: "$500.00 · 100 paying")]),
            DigestChannel(channel: "nbtx", agent: "nbtx", rows: [DigestRow(label: "App downloads", value: "10 yesterday")])])
        let shown = DayDigestPresentation.agents(digest).map(\.agentId)
        XCTAssertEqual(shown.map(AgentCatalog.displayName(for:)), ["NBTX", "Pitch Planner", "Touches"])
        XCTAssertTrue(AgentCatalog.products.isDisjoint(with: AgentCatalog.entries.map(\.id)))
    }

    func testANoteAboutACardNamesTheCardInTheChat() throws {
        let nbtx = try XCTUnwrap(MockFeedData.agentAsks(today: "2026-12-19").asks.first { $0.agent == "nbtx" })
        XCTAssertEqual(nbtx.reference.agent, "nbtx")
        XCTAssertEqual(nbtx.reference.message(note: "Who is the sponsor?"),
                       "About the Feed card “Approve Friday's NBTX newsletter?” (ask-00000000a001):\n\nWho is the sponsor?")
        XCTAssertEqual(nbtx.reference.message(note: ""), "About the Feed card “Approve Friday's NBTX newsletter?” (ask-00000000a001):")
    }

    func testReportsDecodeAndGroupByDay() throws {
        let json = #"{"reports": [{"id": "20261221140038-0123456789ab", "at": "2026-12-21T14:00:38+00:00", "agent": "analyst", "title": "Pitch Planner daily", "summary": "3 sign-ups", "agent_name": "Analytics", "has_text": true}], "problems": []}"#
        let posts = try JSONDecoder().decode(AgentPosts.self, from: Data(json.utf8))
        XCTAssertEqual(posts.reports.first?.agentName, "Analytics")
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T20:00:00Z"))
        let more = posts.reports + [
            AgentPost(id: "b", at: "2026-12-21T05:30:00+00:00", agent: "main", agentName: "Chief of Staff", title: "Late last night"),
            AgentPost(id: "c", at: "2026-12-19T15:00:00+00:00", agent: "sales", agentName: "Sales", title: "Weekly")]
        XCTAssertEqual(AgentPosts.days(more, now: now).map(\.title), ["Today", "Yesterday", "Sat Dec 19"], "days are Central time")
    }
}
