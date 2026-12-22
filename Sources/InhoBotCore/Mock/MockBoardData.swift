import Foundation

/// Sample `/api/digests` answers for mock mode, shaped like the live board's
/// (2026-12-17): today has one missed check and one due later; earlier days
/// this week are all done except one.
public enum MockBoardData {
    public static func digest(date: String?, today: String) -> BoardDigest {
        let day = date ?? today
        let isToday = day == today
        var items: [ChecklistItem] = [
            ChecklistItem(id: "board-sweep", what: "Board sweep ran in the last 75 min", agent: "main", state: .checked, detail: "ran ok 21:35"),
            ChecklistItem(id: "memory-dreaming", what: "Memory dreaming promotion 3 AM", agent: "main", state: .checked, detail: "ran ok 03:00"),
            ChecklistItem(id: "blog-watchdog", what: "Blog watchdog (8 AM)", agent: "qa", state: .checked, detail: "ran ok 08:00"),
            ChecklistItem(id: "blog-sweep-1530", what: "Blog sweep 3:30 PM", agent: "qa", state: .checked, detail: "ran ok 15:30"),
            ChecklistItem(id: "nbtx-news", what: "NBTX daily news run 6 AM", agent: "nbtx", state: .checked, detail: "ran ok 06:00"),
            ChecklistItem(id: "pp-daily-report", what: "Pitch Planner 8 AM user-stats report", agent: "analyst", state: .checked, detail: "ran ok 08:00"),
            ChecklistItem(id: "site-health", what: "Site health check 10:07", agent: "analyst", state: .checked, detail: "ran ok 10:07"),
            ChecklistItem(id: "seo-audit", what: "SEO audit 11 AM (with AI visibility)", agent: "analyst", state: .checked, detail: "ran ok 11:00"),
            ChecklistItem(id: "client-a-weekly-ranking-emails", what: "Client A weekly ranking emails", agent: "analyst", state: .checked, detail: "all 3 arrived"),
            ChecklistItem(id: "sales-outreach-last-batch", what: "Sales outreach hourly batch (last run 4 PM)", agent: "sales", state: .checked, detail: "ran ok 16:00"),
            ChecklistItem(id: "sales-warmup-am", what: "Inbox warm-up 9:30 AM", agent: "sales", state: .checked, detail: "ran ok 09:30"),
            ChecklistItem(id: "support-winback", what: "Pitch Planner win-back 3 PM", agent: "support", state: .checked, detail: "ran ok 15:00"),
            ChecklistItem(id: "digest-content", what: "Content 9 AM digest job ran", agent: "content", state: .checked, detail: "ran ok 09:00"),
        ]
        if isToday {
            items.insert(ChecklistItem(id: "openclaw-guard", what: "Independent job monitor and delivery holds", agent: "qa", state: .missed,
                                       detail: "exit 1: monitor has open incidents"), at: 0)
            items.append(ChecklistItem(id: "site-summaries", what: "Site summaries 8 PM", agent: "qa", state: .pending))
        } else if day.hasSuffix("5") {
            items.insert(ChecklistItem(id: "nbtx-reviews", what: "NBTX reviews standing rule 8 AM", agent: "nbtx", state: .missed,
                                       detail: "no run since yesterday"), at: 0)
        }
        let channels: [DigestChannel] = [
            DigestChannel(channel: "qa", agent: "qa", rows: [
                DigestRow(label: "Merged", value: "5 blogs live, verified"),
                DigestRow(label: "Waiting", value: "0 PRs for your approval"),
            ]),
            DigestChannel(channel: "content", agent: "content", rows: [DigestRow(label: "Stuck", value: "1", warn: true)]),
            DigestChannel(channel: "nbtx", agent: "nbtx", rows: [
                DigestRow(label: "Newsletter", value: "+2 signups → 120 subscribers"),
                DigestRow(label: "Accounts", value: "+1 new"),
                DigestRow(label: "Businesses", value: "2 submitted"),
                DigestRow(label: "App downloads", value: "10 yesterday · 250 in all"),
            ]),
            DigestChannel(channel: "analytics", agent: "analyst", rows: [DigestRow(label: "Client A", value: "3 of 3 reports in")]),
            DigestChannel(channel: "pitch-planner", agent: "pitch-planner", rows: [
                DigestRow(label: "MRR", value: "$500.00 · 100 paying"),
                DigestRow(label: "Signups", value: "3 yesterday · 1 the day before"),
                DigestRow(label: "Coming in", value: "$50.00 by Thu"),
                DigestRow(label: "Cancellations", value: "none"),
            ]),
            DigestChannel(channel: "touches", agent: "touches", rows: [
                DigestRow(label: "New installs", value: "5 yesterday"),
                DigestRow(label: "Reached the paywall", value: "4"),
                DigestRow(label: "Trials started", value: "1"),
            ]),
            DigestChannel(channel: "sales", agent: "sales", rows: [
                DigestRow(label: "Sent", value: "40 (30 new · 10 follow-ups)"),
                DigestRow(label: "Held", value: "7"),
            ]),
            DigestChannel(channel: "support", agent: "support", rows: [DigestRow(label: "Filtered", value: "2 automated")]),
        ]
        let posts: [DayWorkItem]? = isToday ? [
            DayWorkItem(id: "post:whiteboston/08:00", brand: "whiteboston", time: "08:00", state: .checked, detail: "Posted"),
            DayWorkItem(id: "post:nbtx-guide/08:00", brand: "nbtx-guide", time: "08:00", state: .missed, detail: "Late: still needs your OK"),
            DayWorkItem(id: "post:touches/12:00", brand: "touches", time: "12:00", state: .pending, detail: "Approved, posts at 12:00 PM"),
            DayWorkItem(id: "post:pitch-planner/19:00", brand: "pitch-planner", time: "19:00", state: .pending, detail: "Needs your OK"),
        ] : nil
        let blogs: [DayWorkItem]? = isToday ? [
            DayWorkItem(id: "blog:site-a", brand: "site-a", state: .checked, detail: "Merged (PR #320)"),
            DayWorkItem(id: "blog:site-b", brand: "site-b", state: .pending, detail: "Ready for you to merge (PR #321)"),
            DayWorkItem(id: "blog:nbtx", brand: "nbtx", state: .pending, detail: "Not written yet"),
        ] : nil
        return BoardDigest(date: day, today: today, checkedAt: isToday ? "21:40" : "20:40", items: items, channels: channels, errors: [],
                           posts: posts, blogs: blogs)
    }
}

public extension MockBoardData {
    /// A sample Inbox: one email with a code, one form, one notice and two
    /// social items. Names and addresses are made up.
    static func inbox(now: Date = Date()) -> BoardInbox {
        let iso = ISO8601DateFormatter()
        func ago(_ minutes: Double) -> String { iso.string(from: now.addingTimeInterval(-minutes * 60)) }
        let emailEnding = "Thanks,\nJamie\n\nExample Studio LLC, 123 Main St, Sampletown, ST 00000\n"
            + "Don't want these emails? Reply STOP and I won't email you again."
        return BoardInbox(observedAt: iso.string(from: now), messages: [
            InboxMessage(id: String(repeating: "a", count: 24), kind: "message", door: "agentmail", label: "Pitch Planner support",
                         type: "message.received", fromName: "Jordan Lee", fromEmail: "jordan@example.com",
                         subject: "Can I switch to yearly?", text: "Hi! I love the app. Can I switch my plan to yearly and keep my teams?",
                         receivedAt: ago(25), summary: "Asks to switch to the yearly plan",
                         draft: "Hi Jordan,\n\nYes: open Settings → Subscription and pick Yearly. Your teams stay as they are.\n\nJamie",
                         canReply: true, canSpam: true, code: "K7Q2MX", thread: [
                            InboxThreadEntry(who: "us", at: ago(3 * 1440), subject: "Welcome to Pitch Planner",
                                             text: "Hi Jordan,\n\nThanks for trying Pitch Planner! Reply here any time if you have questions about your plan or your teams.\n\nThanks,\nJamie"),
                            InboxThreadEntry(who: "them", at: ago(2 * 1440), subject: "Re: Welcome to Pitch Planner",
                                             text: "Thank you! Setting up my teams now."),
                         ], ending: emailEnding),
            InboxMessage(id: String(repeating: "b", count: 24), kind: "message", door: "leads", label: "Website lead",
                         type: "lead.created", fromName: "Sam Ortiz", fromEmail: "sam@example.com", subject: "",
                         text: "Looking for a new website for my bakery. What does it cost?", site: "WhiteBoston", receivedAt: ago(90),
                         draft: "Hi Sam,\n\nThanks for reaching out! The starter site is $99 a month, live in about two weeks. Want a quick call this week?\n\nJamie",
                         canReply: true, ending: emailEnding),
            InboxMessage(id: String(repeating: "f", count: 24), kind: "message", door: "pp-support", label: "Pitch Planner support",
                         type: "support.message.created", fromName: "Coach Rivera", fromEmail: "rivera@example.com",
                         text: "The practice plan won't print from my iPad. Any ideas?", receivedAt: ago(12),
                         draft: "Hi! Sorry about that. Try Share → Print from the plan screen; if it still fails, send me a screenshot and I'll take a look.",
                         canReply: true),
            InboxMessage(id: String(repeating: "c", count: 24), kind: "notice", door: "nbtx", label: "NBTX Guide",
                         type: "nbtx.business.submission_created", subject: "New business submission",
                         text: "A business asked to be listed in the guide.", receivedAt: ago(300),
                         why: "A new listing to review", canReply: false),
            InboxMessage(id: String(repeating: "g", count: 24), kind: "alert", door: "pp-health", label: "Pitch Planner health",
                         type: "health.sentry.alert", subject: "TypeError: Cannot read properties of undefined (reading 'drills')",
                         text: "12 events in the last hour on /plans/print, 4 users.", receivedAt: ago(35),
                         why: "A new Sentry issue in Pitch Planner", canReply: false),
            InboxMessage(id: String(repeating: "h", count: 24), kind: "alert", door: "pp-health", label: "Pitch Planner health",
                         type: "health.supabase.daily", subject: "Daily check: 2 slow queries",
                         text: "Two queries took over 2 seconds yesterday.", receivedAt: ago(600),
                         why: "The daily database check found something", canReply: false),
        ], social: [
            SocialItem(id: String(repeating: "d", count: 24), kind: "dm", platform: "instagram", brand: "Touches", author: "coach.sample",
                       text: "Does Touches work for U10 teams?", receivedAt: ago(40),
                       draft: "Yes! Touches works great for U10. You can set up your team in a couple of minutes.", code: "SQ4RTW"),
            SocialItem(id: String(repeating: "e", count: 24), kind: "comment", platform: "facebook", brand: "NBTX Guide", author: "Pat K",
                       text: "Love this list, adding the taco place to my weekend!", receivedAt: ago(150),
                       draft: "Enjoy it, Pat! Tell us how the tacos were.", code: "SH7JKP"),
        ])
    }

    /// Mock mode's Claude accounts: made-up addresses on example.com, never real ones.
    static func claudeRouting(now: Date = Date(), content: String = "content", blog: String = "blog",
                                     pr: String = "blog", backup: String? = "backup", openclaw: String = "pr") -> ClaudeRouting {
        let iso = ISO8601DateFormatter()
        func at(_ hours: Double) -> String { iso.string(from: now.addingTimeInterval(hours * 3600)) }
        func route(_ role: String, _ id: String?) -> String {
            guard let id else { return "null" }
            return #"{"role": "\#(role)", "choice": "\#(id)", "email": "\#(id)@example.com"}"#
        }
        func account(_ id: String, session: Int, weekly: Int, resetsIn: Double, level: String, label: String) -> String {
            #"{"id": "\#(id)", "email": "\#(id)@example.com", "status": "signed_in", "stale": false,"#
            + #""windows": [{"id": "five_hour", "title": "Session · 5 hours", "used": \#(session), "resets_at": "\#(at(2))"},"#
            + #"{"id": "seven_day", "title": "Weekly · all models", "used": \#(weekly), "resets_at": "\#(at(resetsIn))"}],"#
            + #""risk": {"level": "\#(level)", "label": "\#(label)", "window_id": "seven_day","#
            + #""reason": "Weekly · all models: about \#(weekly + 20)% projected by reset at the observed pace."}}"#
        }
        let json = #"{"roles": {"content": \#(route("content", content)), "blog": \#(route("blog", blog)), "pr": \#(route("pr", pr))},"#
            + #""content_backup": \#(route("content", backup)), "checked_at": "\#(at(-0.1))","#
            + #""openclaw": {"account": "\#(openclaw)", "email": "\#(openclaw)@example.com","#
            + #""choices": [{"id": "pr", "email": "pr@example.com"}, {"id": "backup", "email": "backup@example.com"}]}, "accounts": ["#
            + [account("content", session: 5, weekly: 49, resetsIn: 40, level: "green", label: "On track"),
               account("blog", session: 1, weekly: 11, resetsIn: 150, level: "green", label: "On track"),
               account("pr", session: 64, weekly: 88, resetsIn: 70, level: "yellow", label: "Tight"),
               account("backup", session: 0, weekly: 23, resetsIn: 20, level: "green", label: "On track")].joined(separator: ",")
            + "]}"
        return try! JSONDecoder().decode(ClaudeRouting.self, from: Data(json.utf8))
    }

    /// Mock mode's PRs & issues: made-up repos, every board state the owner would act on.
    static func work(now: Date = Date()) -> BoardWork {
        let iso = ISO8601DateFormatter()
        func ago(_ hours: Double) -> String { iso.string(from: now.addingTimeInterval(-hours * 3600)) }
        func row(_ kind: String, _ repo: String, _ n: Int, _ title: String, _ status: String, _ label: String, _ why: String,
                 hours: Double, action: String? = nil, reason: String? = nil, summary: String = "", comment: String? = nil) -> String {
            var fields = [#""kind": "\#(kind)""#, #""repo": "example/\#(repo)""#, #""number": \#(n)"#, #""title": "\#(title)""#,
                          #""url": "https://github.com/example/\#(repo)/\#(kind == "pr" ? "pull" : "issues")/\#(n)""#,
                          #""updated_at": "\#(ago(hours))""#, #""key": "work|example/\#(repo)#\#(n)""#, #""status": "\#(status)""#,
                          #""label": "\#(label)""#, #""why": "\#(why)""#, #""summary": "\#(summary)""#]
            if let action { fields.append(#""action": "\#(action)""#) }
            if let reason { fields.append(#""reason": "\#(reason)""#) }
            if let comment { fields.append(#""last_comment": {"at": "\#(ago(hours))", "text": "\#(comment)"}"#) }
            return "{" + fields.joined(separator: ", ") + "}"
        }
        let prs = [
            row("pr", "pitch-planner", 541, "Print view: keep drills on one page", "merge_ready", "Ready to merge",
                "Claude and Codex both approved this exact version against the current main, and checks pass.", hours: 2,
                action: "merge", summary: "Stops drills splitting across pages when a plan is printed."),
            row("pr", "nbtxguide", 212, "Listing page: show opening hours", "conflict", "Needs an update",
                "It conflicts with the main branch. QA has to update it before review.", hours: 30,
                summary: "Adds opening hours to each business listing."),
            row("pr", "touches", 88, "Team invite link copy fix", "reviewing", "Re-check needed",
                "Claude and Codex approved this version against an older main; main moved. QA re-checks it before your OK.", hours: 9),
            row("pr", "jlane-site", 74, "Blog: add reading time", "changes", "Changes asked",
                "Codex asked for changes. QA fixes them and reviews again.", hours: 50),
            row("pr", "touches", 91, "Onboarding: second screen copy", "draft", "Draft", "An agent is still working on it.", hours: 4),
        ]
        let issues = [
            row("issue", "nbtxguide", 190, "Which categories should the Events page show?", "needs_you", "Needs you",
                "An agent needs your decision before anyone can work on it.", hours: 20, action: "reply", reason: "decision",
                summary: "The Events page can show every category or only family ones.",
                comment: "Should Events list every category, or only family-friendly ones? I need your call before I build it."),
            row("issue", "pitch-planner", 530, "Sentry: TypeError reading drills on /plans/print", "needs_you", "Needs you",
                "The watcher tried 3 times and stopped. Tap Try again or give it more detail.", hours: 6, action: "retry", reason: "budget"),
            row("issue", "touches", 64, "Add a dark app icon", "open", "Not queued",
                "Nobody is assigned. Tap Go ahead to queue it for the watcher, or Won't do.", hours: 72, action: "queue"),
            row("issue", "nbtxguide", 201, "Fix broken map pin on mobile", "watcher", "Watcher working on it",
                "The watcher is turning it into a PR now.", hours: 1),
        ]
        let json = #"{"data": {"prs": [\#(prs.joined(separator: ","))], "issues": [\#(issues.joined(separator: ","))], "#
            + #""refreshed_at": "\#(ago(0.1))"}, "refreshing": false, "error": null}"#
        return BoardWork(json: try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)))
    }

    /// Mock mode's drop folder: made-up files of each kind. Text files read from `dropText`; the app draws the image
    /// and PDF itself; video and audio play only from the board.
    static func dropListing(now: Date = Date()) -> DropListing {
        func file(_ path: String, _ size: Int64, hours: Double, _ kind: DropFile.Kind) -> DropFile {
            let parts = path.split(separator: "/")
            return DropFile(path: path, name: String(parts.last!), folder: parts.dropLast().joined(separator: "/"),
                            size: size, modified: now.addingTimeInterval(-hours * 3600).timeIntervalSince1970, kind: kind)
        }
        return DropListing(folder: "/Users/sample/Drop", files: [
            file("reports/weekly-ranking-sample-realty.md", 2_840, hours: 0.4, .markdown),
            file("screenshots/home-page.png", 412_000, hours: 2, .image),
            file("From-Jamie/IMG_0042.mov", 48_200_000, hours: 2.5, .video),
            file("videos/touches-demo.mp4", 18_400_000, hours: 3, .video),
            file("notes/ideas.txt", 640, hours: 5, .text),
            file("reports/ranking-summary.pdf", 96_000, hours: 26, .pdf),
            file("data/sites.csv", 310, hours: 30, .text),
            file("README.md", 390, hours: 72, .markdown),
        ])
    }

    static func dropText(_ path: String) -> String? {
        switch path {
        case "reports/weekly-ranking-sample-realty.md":
            return """
            # Weekly ranking check: Sample Realty

            Checked **Friday** from Sampletown, ST. Measurement only; nobody was contacted.

            ## Counts

            | Platform | This week | Last week |
            | --- | :---: | :---: |
            | Google page 1 | 2 of 3 | 1 of 3 |
            | AI Overviews | 1 of 3 | 1 of 3 |
            | ChatGPT | 3 of 5 | 2 of 5 |

            ## What changed

            - Now on page 1 for *homes for sale in Sampletown*.
            - ChatGPT names Sample Realty second for "best realtor in Sampletown".
              Last week it wasn't named.
            - [ ] Check the map pack again next week (location-skewed).
            - [x] Added competitor notes.

            > The map pack is always location-skewed, because the checking browser reads Sampletown.

            1. Example Homes ranks first for two queries.
            2. Their pages have fresh neighborhood guides.

            ---

            Raw query: `best realtor in Sampletown`

            ```
            query,position,ai_overview
            homes for sale in sampletown,4,yes
            ```
            """
        case "notes/ideas.txt":
            return "Ideas from Collab\n\n1. Shorter weekly emails.\n2. A sample landing page for the spring promo.\n3. Ask Chief of Staff to group the ranking reports by site.\n"
        case "data/sites.csv":
            return "site,day,queries\nSample Realty,Friday,3\nExample Homes,Tuesday,3\nDemo Studio,Thursday,3\n"
        case "README.md":
            return "# Drop folder\n\nFiles here show on your iPhone in the InhoBot app (More > Drop folder), newest first.\n\n- Put any file here: Markdown, text, images, videos, audio, PDFs.\n- Subfolders are fine. Names starting with a dot are hidden.\n"
        default:
            return nil
        }
    }
}
