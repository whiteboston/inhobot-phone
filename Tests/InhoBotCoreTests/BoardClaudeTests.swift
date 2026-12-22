import Foundation
import XCTest
@testable import InhoBotCore

/// The Claude switcher and review videos, against a fake board.
final class BoardClaudeTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!

    private func client(signedIn: Bool = true) -> BoardClient {
        let session = signedIn ? BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture) : nil
        return BoardClient(baseURL: base, store: InMemoryBoardSessionStore(session), protocolClasses: [FakeBoardProtocol.self])
    }

    /// The board's shape (claude_routing.status()), with made-up addresses.
    private let routingJSON = #"""
    {"roles": {"content": {"role": "content", "choice": "content", "email": "a@example.com", "config_directory": "/x"},
               "blog": {"role": "blog", "choice": "primary", "email": "b@example.com"},
               "pr": {"role": "pr", "choice": "backup2", "email": "p@example.com"}},
     "content_backup": {"role": "content", "choice": "backup", "email": "k@example.com"},
     "accounts": [
       {"id": "content", "email": "a@example.com", "status": "signed_in", "stale": false, "captured_at": "2026-12-18T22:52:24.839781+00:00",
        "windows": [{"id": "five_hour", "title": "Session · 5 hours", "used": 5.0, "resets_at": "2026-12-18T23:10:00+00:00", "reset_label": null},
                    {"id": "seven_day", "title": "Weekly · all models", "used": 49.4, "resets_at": "2026-12-20T12:00:00+00:00", "reset_label": null}],
        "risk": {"level": "green", "label": "On track", "window_id": "seven_day", "window_title": "Weekly · all models",
                 "reason": "fine", "projected_used_at_reset": 55.3, "sample_hours": 22.25}},
       {"id": "pr", "email": "p@example.com", "status": "signed_out", "stale": true, "windows": [], "risk": {}},
       {"id": "backup", "email": "k@example.com", "status": "signed_in",
        "windows": [{"id": "seven_day", "title": "Weekly · all models", "used": 120, "resets_at": "2026-12-19T08:00:00Z"}],
        "risk": {"level": "yellow", "label": "Tight", "window_id": "seven_day", "reason": "Fast pace"}}],
     "checked_at": "2026-12-18T22:52:26.117161+00:00", "new_jobs_only": true}
    """#

    func testRoutingDecodesTheBoardShape() async throws {
        FakeBoardProtocol.reset { [routingJSON] request in
            XCTAssertEqual(request.url?.path, "/api/claude-routing")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            return .init(status: 200, body: Data(routingJSON.utf8))
        }
        let routing = try await client().claudeRouting()
        XCTAssertEqual(routing.roles["content"]?.accountId, "content")
        XCTAssertEqual(routing.roles["blog"]?.accountId, "blog", "primary is the lane's own account")
        XCTAssertEqual(routing.roles["pr"]?.accountId, "pr", "backup2 is the PR account")
        XCTAssertEqual(routing.contentBackup?.accountId, "backup")
        XCTAssertEqual(routing.accounts.count, 3)
        XCTAssertEqual(routing.accounts[0].windows.map(\.percent), [5, 49])
        XCTAssertEqual(routing.accounts[2].windows[0].percent, 100, "usage is capped at 100%")
        XCTAssertTrue(routing.accounts[2].risk?.isWarning == true)
        XCTAssertFalse(routing.accounts[1].signedIn)
        XCTAssertNotNil(routing.checkedDate)
        XCTAssertEqual(routing.accountsByReset.map(\.id), ["backup", "content", "pr"], "soonest weekly reset first, none last")
        XCTAssertEqual(routing.lanes(using: "pr"), ["PR review jobs"])
    }

    func testChangingALaneSendsTheBoardsOwnerRequest() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/claude-routing")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "claude-routing")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            if body["target"] as? String == "backup" {
                XCTAssertTrue(body["account"] is NSNull, "turning the backup off sends null")
                return .init(status: 200, body: Data(#"{"ok": true, "route": null, "new_jobs_only": true}"#.utf8))
            }
            XCTAssertEqual(body["role"] as? String, "pr")
            XCTAssertEqual(body["account"] as? String, "content")
            return .init(status: 200, body: Data(#"{"ok": true, "route": {"role": "pr", "email": "a@example.com"}, "new_jobs_only": true}"#.utf8))
        }
        let email = try await client().setClaudeRoute(role: "pr", account: "content")
        XCTAssertEqual(email, "a@example.com")
        let off = try await client().setClaudeRoute(role: "content", account: nil, backup: true)
        XCTAssertNil(off)
    }

    func testOpenClawAccountDecodesAndIsOptional() async throws {
        let withOpenClaw = routingJSON.replacingOccurrences(of: #""new_jobs_only": true}"#, with: #""new_jobs_only": true,"#
            + #""openclaw": {"account": "pr", "email": "p@example.com", "choices": [{"id": "pr", "email": "p@example.com"}, {"id": "backup", "email": "k@example.com"}]}}"#)
        XCTAssertNotEqual(withOpenClaw, routingJSON)
        FakeBoardProtocol.reset { _ in .init(status: 200, body: Data(withOpenClaw.utf8)) }
        let routing = try await client().claudeRouting()
        XCTAssertEqual(routing.openclaw?.account, "pr")
        XCTAssertEqual(routing.openclaw?.choices.map(\.email), ["p@example.com", "k@example.com"])
        XCTAssertNil(routing.openclaw?.error)
        FakeBoardProtocol.reset { [routingJSON] _ in .init(status: 200, body: Data(routingJSON.utf8)) }
        let older = try await client().claudeRouting()
        XCTAssertNil(older.openclaw, "an older board has no OpenClaw row")
        let broken = routingJSON.replacingOccurrences(of: #""new_jobs_only": true}"#, with: #""new_jobs_only": true, "openclaw": {"error": "OpenClaw config unreadable."}}"#)
        FakeBoardProtocol.reset { _ in .init(status: 200, body: Data(broken.utf8)) }
        let unreadable = try await client().claudeRouting()
        XCTAssertEqual(unreadable.openclaw?.error, "OpenClaw config unreadable.")
        XCTAssertEqual(unreadable.openclaw?.choices, [])
    }

    func testSwitchingOpenClawSendsTheOwnerRequestAndWaits() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/openclaw-account")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Ops-Action"), "openclaw-account")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            XCTAssertEqual(request.timeoutInterval, 150, "the board waits for the gateway's reload before answering")
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            XCTAssertEqual(body as NSDictionary, ["account": "backup"])
            return .init(status: 200, body: Data(#"{"ok": true, "account": "backup", "email": "k@example.com", "changed": true, "restart": "gateway"}"#.utf8))
        }
        let result = try await client().setOpenClawAccount("backup")
        XCTAssertEqual(result, BoardClient.OpenClawSwitch(email: "k@example.com", changed: true, restart: "gateway"))
        FakeBoardProtocol.reset { _ in
            .init(status: 400, body: Data(#"{"error": "k@example.com is signed out or mismatched. Nothing changed."}"#.utf8))
        }
        do {
            _ = try await client().setOpenClawAccount("backup")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? BoardError, .refused("k@example.com is signed out or mismatched. Nothing changed."))
        }
    }

    func testARefusedChangeShowsTheBoardsReason() async {
        FakeBoardProtocol.reset { _ in
            .init(status: 400, body: Data(#"{"error": "Choose a valid signed-in account. Route unchanged."}"#.utf8))
        }
        do {
            _ = try await client().setClaudeRoute(role: "blog", account: "pr")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? BoardError, .refused("Choose a valid signed-in account. Route unchanged."))
        }
        FakeBoardProtocol.reset { _ in
            .init(status: 503, body: Data(#"{"error": "Account check unavailable. Refresh routing before trying again."}"#.utf8))
        }
        do {
            _ = try await client().setClaudeRoute(role: "blog", account: "pr")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? BoardError, .refused("Account check unavailable. Refresh routing before trying again."))
        }
    }

    func testVideoDownloadsWithHerSignIn() async throws {
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/video")
            XCTAssertEqual(request.url?.query, "item=reel-1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            return .init(status: 200, headers: ["Content-Type": "video/mp4"], body: bytes)
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "board-video-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        try await client().downloadVideo("/video?item=reel-1", to: file)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testOnlyTheBoardsOwnVideoPathIsFetched() async {
        FakeBoardProtocol.reset { _ in XCTFail("nothing should be fetched"); return .init(status: 200) }
        let file = FileManager.default.temporaryDirectory.appending(path: "nope.mp4")
        for path in ["https://evil.example.com/video?item=x", "/asset?path=a.png", "//evil.example.com/video?item=x"] {
            do {
                try await client().downloadVideo(path, to: file)
                XCTFail("\(path) should be refused")
            } catch {
                XCTAssertEqual(error as? BoardError, .badResponse("Not a board video."), path)
            }
        }
    }

    func testAMissingVideoSaysSo() async {
        FakeBoardProtocol.reset { _ in .init(status: 403, body: Data(#"{"error": "Not an exposed exact video"}"#.utf8)) }
        do {
            try await client().downloadVideo("/video?item=gone", to: FileManager.default.temporaryDirectory.appending(path: "gone.mp4"))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? BoardError, .refused("This video is no longer on the board."))
        }
    }

    func testCardsExposeOnlyTheBoardsVideoLink() throws {
        let cards = try JSONDecoder().decode([JSONValue].self, from: Data(#"""
        [{"id": "a", "local_video_url": "/video?item=reel-1"}, {"id": "b", "local_video_url": "https://x.example/v.mp4"}, {"id": "c"}]
        """#.utf8))
        XCTAssertEqual(cards.map { BoardCard($0).localVideoURL }, ["/video?item=reel-1", nil, nil])
    }
}
