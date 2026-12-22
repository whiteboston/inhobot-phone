import Foundation
import XCTest
@testable import InhoBotCore

/// The board's last answers kept on the iPhone: shown at once, refreshed behind.
final class BoardCacheTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "board-cache-" + UUID().uuidString, directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func client(signedIn: Bool = true) -> BoardClient {
        let session = signedIn ? BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture) : nil
        return BoardClient(baseURL: base, store: InMemoryBoardSessionStore(session), cacheRoot: root,
                           protocolClasses: [FakeBoardProtocol.self])
    }

    private let workJSON = #"{"data": {"prs": [{"key": "work|a/b#1", "kind": "pr", "repo": "a/b", "number": 1, "status": "merge_ready"}], "issues": [], "refreshed_at": "2026-12-18T10:00:00Z"}, "refreshing": false}"#
    private let digestJSON = #"{"date": "2026-12-18", "today": "2026-12-18", "items": [{"id": "a", "what": "A", "agent": "main", "state": "checked", "detail": ""}], "channels": []}"#

    func testCacheKeepsWhatWasSavedOneFolderPerBoard() throws {
        let cache = BoardCache(root: root, origin: "https://mac.example.ts.net:8443")
        XCTAssertEqual(cache.folder.lastPathComponent, "mac.example.ts.net-8443")
        let saved = Date(timeIntervalSince1970: 1_797_000_000)
        cache.save(Data("{}".utf8), as: "work", now: saved)
        let loaded = try XCTUnwrap(cache.load("work"))
        XCTAssertEqual(loaded.data, Data("{}".utf8))
        XCTAssertEqual(loaded.savedAt.timeIntervalSince1970, saved.timeIntervalSince1970, accuracy: 1)
        XCTAssertNil(BoardCache(root: root, origin: "https://other.ts.net:8443").load("work"))
        // Names are file names: nothing that could leave the folder.
        cache.save(Data("x".utf8), as: "../escape")
        XCTAssertNil(cache.load("../escape"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "escape.json").path))
        cache.clear()
        XCTAssertNil(cache.load("work"))
    }

    func testOldDigestsArePrunedWhenANewOneIsSaved() {
        let cache = BoardCache(root: root, origin: base.absoluteString)
        let now = Date()
        cache.save(Data("{}".utf8), as: "digest-2026-12-01", now: now.addingTimeInterval(-11 * 86_400))
        cache.save(Data("{}".utf8), as: "work", now: now.addingTimeInterval(-11 * 86_400))
        cache.save(Data("{}".utf8), as: "digest-today", now: now)
        XCTAssertNil(cache.load("digest-2026-12-01"))
        XCTAssertNotNil(cache.load("work"))
        XCTAssertNotNil(cache.load("digest-today"))
    }

    func testReadsAreSavedAndCanBeShownBeforeTheBoardAnswers() async throws {
        FakeBoardProtocol.reset { [workJSON, digestJSON] request in
            switch request.url?.path {
            case "/api/work": return .init(status: 200, body: Data(workJSON.utf8))
            case "/api/digests": return .init(status: 200, body: Data(digestJSON.utf8))
            case "/api/board": return .init(status: 200, body: Data(#"{"cards": [{"id": "c1"}], "decisions": [], "requests": []}"#.utf8))
            default: return .init(status: 404)
            }
        }
        let first = client()
        XCTAssertNil(first.cachedWork())
        _ = try await first.work()
        _ = try await first.digests()
        _ = try await first.digests(date: "2026-12-17")
        _ = try await first.board()

        // A fresh launch: nothing fetched yet, everything already there.
        let next = client()
        XCTAssertEqual(next.cachedWork()?.work.prs.first?.number, 1)
        XCTAssertEqual(next.cachedDigest()?.digest.items.first?.id, "a")
        XCTAssertEqual(next.cachedDigest(date: "2026-12-17")?.digest.date, "2026-12-18")
        XCTAssertNil(next.cachedDigest(date: "2026-12-16"))
        XCTAssertEqual(next.cachedBoard()?.board.cards.count, 1)
    }

    func testAnEmptyListWhileTheBoardReadsGitHubDoesNotReplaceTheSavedOne() async throws {
        var reply = workJSON
        FakeBoardProtocol.reset { _ in .init(status: 200, body: Data(reply.utf8)) }
        let board = client()
        _ = try await board.work()
        reply = #"{"data": {"prs": [], "issues": [], "refreshed_at": null}, "refreshing": true}"#
        let empty = try await board.work()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(board.cachedWork()?.work.prs.count, 1)
    }

    func testSigningOutOrAnEndedSignInDeletesTheSavedCopy() async throws {
        FakeBoardProtocol.reset { [workJSON] _ in .init(status: 200, body: Data(workJSON.utf8)) }
        let board = client()
        _ = try await board.work()
        XCTAssertNotNil(board.cachedWork())
        try await board.signOut()
        XCTAssertNil(board.cachedWork())

        _ = try await client().work()
        FakeBoardProtocol.reset { _ in .init(status: 401) }
        let expired = client()
        XCTAssertNotNil(expired.cachedWork())
        do {
            _ = try await expired.work()
            XCTFail("expected sessionExpired")
        } catch let error as BoardError {
            XCTAssertEqual(error, .sessionExpired)
        }
        XCTAssertNil(expired.cachedWork())
    }

    func testNoCacheUnlessAsked() async throws {
        FakeBoardProtocol.reset { [workJSON] _ in .init(status: 200, body: Data(workJSON.utf8)) }
        let plain = BoardClient(baseURL: base, store: InMemoryBoardSessionStore(BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)),
                                protocolClasses: [FakeBoardProtocol.self])
        _ = try await plain.work()
        XCTAssertNil(plain.cache)
        XCTAssertNil(plain.cachedWork())
    }
}
