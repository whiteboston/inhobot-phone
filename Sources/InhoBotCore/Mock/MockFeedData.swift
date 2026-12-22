import Foundation

/// Sample `/api/board` and `/api/sales` answers for mock mode and tests,
/// shaped like the live board's (2026-12-18). Names, addresses and text are
/// made up.
public enum MockFeedData {
    public static func board(today: String) -> BoardSnapshot {
        BoardSnapshot(json: decode(boardJSON.replacingOccurrences(of: "TODAY", with: today)))
    }

    public static func sales() -> BoardSales {
        BoardSales(json: decode(salesJSON))
    }

    /// Sample agent asks (`/api/asks`).
    public static func agentAsks(today: String = "") -> AgentAskFeed {
        AgentAskFeed(json: decode(asksJSON.replacingOccurrences(of: "TODAY", with: today)))
    }

    static let asksJSON = #"""
    {"asks": [
      {"id": "ask-00000000a004", "agent": "content", "agent_name": "Content", "group": "Content",
       "title": "Post the Touches juggling video at 9 AM, or swap in a quote video?",
       "body": "A voice-over runs while the app counts a juggling clip. Your rule rotates quote videos and app clips.",
       "options": ["Post it", "Swap it"], "confirm": ["Post it"], "confirm_text": "",
       "version": 1, "created_at": "2026-12-19T14:00:00Z", "updated_at": "2026-12-19T14:00:00Z", "status": "open",
       "post": "content:touches:TODAY:0900"},
      {"id": "ask-00000000a001", "agent": "nbtx", "agent_name": "NBTX", "group": "NBTX",
       "title": "Approve Friday's NBTX newsletter?",
       "body": "**This week:** five holiday markets, the new Main Street bakery and the parade route.\n\nSponsor block: Sample Outfitters. Goes to 1,000 readers Friday at 9 AM.\n\nPreview: https://example.com/newsletter-preview",
       "options": ["Approve", "Hold"], "confirm": ["Approve"], "confirm_text": "Sends the newsletter to 1,000 readers Friday at 9 AM.",
       "version": 1, "created_at": "2026-12-19T13:00:00Z", "updated_at": "2026-12-19T13:00:00Z", "status": "open"},
      {"id": "ask-00000000a002", "agent": "main", "agent_name": "Main", "group": "Main",
       "title": "Renew the example.app domain for a year?",
       "body": "It renews on Dec 28. The registrar has it at the usual yearly price; nothing else uses the card.",
       "options": ["Renew", "Let it lapse", "Ask me later"], "confirm": ["Renew"], "confirm_text": "",
       "version": 1, "created_at": "2026-12-19T12:00:00Z", "updated_at": "2026-12-19T12:00:00Z", "status": "open"}
    ],
    "results": [
      {"id": "ask-00000000a003", "agent": "nbtx", "agent_name": "NBTX", "group": "NBTX", "title": "Approve the Dec 12 NBTX newsletter?",
       "answer": "Approve", "answered_at": "2026-12-19T11:00:00Z", "state": "done",
       "message": "Saved revision 1 as two Resend drafts, one per NBTX list for 1,000 unique recipients. Nothing was sent. Send it from Resend when you’re ready.",
       "link": "https://example.com/broadcast"}
    ]}
    """#

    static func decode(_ text: String) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null
    }

    static let boardJSON = #"""
    {
      "cards": [
        {"id": "content:touches:TODAY:0900", "kind": "content", "brand": "touches", "date": "TODAY", "run": "09:00",
         "item": "TODAY-touches-carousel-03-coach-tips-v2", "state": "review", "holds": [], "version": "v-touch-2", "made_at": "TODAYT06:00:00-06:00",
         "approval_identity": "ai1:touch2abc", "previews": ["previews/touches/slide1.jpg", "previews/touches/slide2.jpg"],
         "media": [{"kind": "image"}, {"kind": "image"}], "caption": "Three drills your U10s will actually enjoy. Save this for Thursday practice.",
         "first_comment_text": "Which one are you trying first?", "media_matches_manifest": true},
        {"id": "content:nbtx-guide:TODAY:1200", "kind": "content", "brand": "nbtx-guide", "date": "TODAY", "run": "12:00",
         "item": "TODAY-nbtx-guide-video-holiday-markets-v1", "state": "review", "holds": [], "version": "v-nbtx-1",
         "approval_identity": "ai1:nbtx1def", "previews": ["previews/nbtx/frame.jpg"], "media": [{"kind": "video"}],
         "caption": "Five holiday markets in Sampletown this weekend."},
        {"id": "content:jl:TODAY:1500", "kind": "content", "brand": "jl", "date": "TODAY", "run": "15:00",
         "item": "TODAY-jl-reel-founder-day-v3", "state": "review", "holds": [], "version": "v-jl-3", "approval_identity": "ai1:jl3"},
        {"id": "content:whiteboston:TODAY:1000", "kind": "content", "brand": "whiteboston", "date": "TODAY", "run": "10:00",
         "item": "TODAY-wb-carousel-agent-sites-v1", "state": "review", "holds": [], "version": "v-wb-1", "approval_identity": "ai1:wb1"},
        {"id": "blogs:pitch:TODAY", "kind": "blogs", "site": "pitch", "date": "TODAY",
         "pr": {"state": "open", "draft": false, "branch": "content/pitch-pricing-guide", "title": "Guide: How to price a pitch deck",
                "number": 412, "url": "https://example.invalid/pr/412"}, "pr_url": "https://example.invalid/pr/412",
         "version": "v-pr-412", "approval_identity": "ai1:pr412"},
        {"id": "blogs:site-a:TODAY", "kind": "blogs", "site": "site-a", "date": "TODAY",
         "pr": {"state": "open", "draft": false, "branch": "codex/blog/site-a/TODAY", "title": "Blog: Winter staging tips", "number": 77}},
        {"id": "content:riverside-fc:TODAY:1100", "kind": "content", "brand": "riverside-fc", "date": "TODAY", "run": "11:00",
         "state": "producing", "owner_action": {"key": "riverside-fc|story", "kind": "feedback",
           "plain": {"type": "options", "title": "Pick the next Riverside FC story", "why": "The agent has three ideas and needs one.",
             "choices": [{"answer": "a", "label": "Match recap", "detail": "Saturday's 3-1 win, with the goal clips"},
                         {"answer": "b", "label": "Player spotlight", "detail": "A new player's first season, from the interview"},
                         {"answer": "skip", "label": "Skip it", "detail": "Nothing posts in this slot"}]}}},
        {"id": "content:touches:TODAY:1600", "kind": "content", "brand": "touches", "date": "TODAY", "run": "16:00",
         "state": "producing", "owner_action": {"key": "touches|spend|1600", "kind": "spend", "next_action": "render-1600",
           "spend": {"for": "Touches 4 PM reel", "what": "an AI voice-over and 2 b-roll clips", "credits": 1800}}},
        {"id": "content:jl:TODAY:1800", "kind": "content", "brand": "jl", "date": "TODAY", "run": "18:00",
         "state": "held", "holds": ["owner hold"], "owner_action": {"key": "jl|hold", "kind": "hold", "reason": "On hold"}},
        {"id": "content:pitch-planner:TODAY:0800", "kind": "content", "brand": "pitch-planner", "date": "TODAY", "run": "08:00",
         "state": "producing", "owner_action": {"key": "pp|credits-small", "kind": "spend",
           "plain": {"type": "fyi", "title": "Agents are covering 400 credits"}, "spend": {"for": "PP", "what": "b-roll", "credits": 400}}},
        {"id": "code:pr:inhobot-phone#3", "kind": "code", "pr": {"state": "open", "draft": false, "number": 3}}
      ],
      "decisions": [
        {"id": "content:jl:TODAY:1500", "choice": "approve", "current": true, "owner": true, "receipt": "decision-aaa",
         "recorded_at": "2026-12-18T13:00:00Z", "verified": true},
        {"id": "content:nbtx-guide:TODAY:1200", "choice": "changes", "owner": true, "verified": true, "receipt": "decision-ccc",
         "recorded_at": "2026-12-19T15:00:00Z", "note": "Too busy. One market per slide and bigger text.",
         "snapshot": {"item": "TODAY-nbtx-guide-video-holiday-markets-v0", "brand": "nbtx-guide"},
         "outcome": {"status": "applied", "detail": "v1 shows one market per slide, with bigger text.", "at": "2026-12-19T18:00:00Z", "by": "agent:content"}},
        {"id": "content:touches:2026-12-17:1500", "choice": "changes", "owner": true, "verified": true, "receipt": "decision-eee",
         "recorded_at": "2026-12-19T19:30:00Z", "note": "Drop the voice-over, keep the music.",
         "snapshot": {"item": "2026-12-17-touches-reel-no-steps-v1", "brand": "touches"},
         "outcome": {"status": "claimed", "detail": null, "at": "2026-12-19T20:00:00Z", "by": "agent:content"}}
      ],
      "requests": [
        {"action": "nudge", "verified": true, "owner": true, "card": "content:whiteboston:TODAY:1000", "version": "v-wb-1",
         "note": "Use the new logo", "recorded_at": "2026-12-18T12:00:00Z", "receipt": "request-bbb"},
        {"action": "nudge", "verified": true, "owner": true, "card": "content:touches:TODAY:0900", "version": "v-touch-1",
         "note": "Make the first slide's title bigger", "recorded_at": "2026-12-18T09:00:00Z", "receipt": "request-ddd",
         "outcome": {"status": "made", "detail": "v2 has the bigger title on slide 1.", "at": "2026-12-18T11:00:00Z", "by": "agent:content"}},
        {"action": "nudge", "verified": true, "owner": true, "card": "content:riverside-fc:TODAY:1100", "answer": "a",
         "note": "Match recap", "recorded_at": "2026-12-18T10:00:00Z", "receipt": "request-fff"}
      ],
      "parked": {}
    }
    """#

    static let salesJSON = #"""
    {
      "available": true, "run_hours": "9 AM to 4 PM, hourly",
      "batch": {"source": "planner", "emails": [
        {"key": "k1", "digest": "d1", "business": "Sample Realty One", "to": "owner@one.example", "step": 1,
         "subject": "A faster website for Sample Realty One", "body": {"text": "Hi Dana,\n\nI build fast agent websites..."}},
        {"key": "k2", "digest": "d2", "business": "Sample Homes Two", "to": "team@two.example", "step": 2,
         "thread_subject": "Re: your listings page", "body": {"text": "Hi again,\n\nFollowing up on..."}},
        {"key": "k3", "digest": "d3", "business": "Sample Group Three", "to": "hello@three.example", "step": 1,
         "subject": "Quick idea for Sample Group Three", "approved_at": "2026-12-18T14:00:00Z"},
        {"key": "k4", "digest": "d4", "business": "Sample Partners Four", "to": "info@four.example", "step": 1,
         "subject": "Hello from WhiteBoston"},
        {"key": "k5", "digest": "d5", "business": "Sample Flowers Eight", "to": "hi@eight.example", "step": 1,
         "subject": "Reach local buyers", "template_approved": true}
      ]},
      "approval": {"send_enabled": true, "statuses": {"k4": {"status": "sent"}},
                   "board_waiting": [{"key": "k3", "business": "Sample Group Three"}]},
      "warm": {"source": "hourly", "leads": [
        {"business": "Sample Homes Five", "name": "Sam", "email": "sam@five.example", "campaign": "agents", "status": "replied",
         "last_from_them": "2026-12-17T20:10:00Z", "quiet_days": 1, "said": "Can you send pricing?", "waiting_on_us": true},
        {"business": "Sample Realty Six", "name": "Jo", "email": "jo@six.example", "campaign": "agents",
         "next_step": "Send the demo link", "waiting_on_us": true},
        {"business": "Sample Group Seven", "name": "Lee", "waiting_on_us": false}
      ]}
    }
    """#
}
