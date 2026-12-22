import XCTest
@testable import InhoBotCore

final class DropFolderTests: XCTestCase {
    private let base = URL(string: "https://mac.example.ts.net:8443")!
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appending(path: "drop-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func client() -> BoardClient {
        let session = BoardSession(cookie: "v1.sig", origin: base.absoluteString, expiresAt: .distantFuture)
        return BoardClient(baseURL: base, store: InMemoryBoardSessionStore(session), cacheRoot: root,
                           protocolClasses: [FakeBoardProtocol.self])
    }

    private let listingJSON = #"""
    {"folder": "/Users/someone/Drop", "truncated": false, "files": [
      {"path": "reports/week 1+2.md", "name": "week 1+2.md", "folder": "reports", "size": 2048, "modified": 1766100000.5, "kind": "markdown"},
      {"path": "clip.mov", "name": "clip.mov", "folder": "", "size": 9000000, "modified": 1766000000, "kind": "video"},
      {"path": "deck.key", "name": "deck.key", "folder": "", "size": 10, "modified": 1765000000, "kind": "something-new"}
    ]}
    """#

    func testListingDecodesAndIsSavedForTheNextOpen() async throws {
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/api/drop")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "ops_session=v1.sig")
            return .init(status: 200, body: Data(self.listingJSON.utf8))
        }
        let listing = try await client().dropListing()
        XCTAssertEqual(listing.files.map(\.kind), [.markdown, .video, .other])
        XCTAssertEqual(listing.files[0].modifiedDate, Date(timeIntervalSince1970: 1766100000.5))
        XCTAssertEqual(listing.displayFolder, "~/Drop")
        XCTAssertTrue(listing.files[0].opensInApp)
        XCTAssertTrue(listing.files[1].opensInApp)
        XCTAssertFalse(listing.files[2].opensInApp)
        XCTAssertEqual(client().cachedDropListing()?.listing, listing)
    }

    func testFileURLEncodesSpacesPlusesAndFolders() async {
        let url = await client().dropFileURL("reports/week 1+2.md")
        XCTAssertEqual(url.absoluteString, "https://mac.example.ts.net:8443/drop/file?path=reports%2Fweek%201%2B2.md")
    }

    func testDownloadSavesTheFileAndExplainsAMissingOne() async throws {
        let file = DropFile(path: "notes/a.md", name: "a.md", folder: "notes", size: 3, modified: 1, kind: .markdown)
        FakeBoardProtocol.reset { request in
            XCTAssertEqual(request.url?.path, "/drop/file")
            XCTAssertEqual(request.url?.query, "path=notes%2Fa.md")
            return .init(status: 200, body: Data("# A".utf8))
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appending(path: "a.md")
        try await client().downloadDropFile(file, to: target)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "# A")

        FakeBoardProtocol.reset { _ in .init(status: 404, body: Data(#"{"error": "Not a file"}"#.utf8)) }
        do {
            try await client().downloadDropFile(file, to: target)
            XCTFail("expected an error")
        } catch let error as BoardError {
            XCTAssertEqual(error, .refused("This file is no longer in the drop folder."))
        }
    }

    func testCacheKeyChangesWhenTheFileChangesAndNamesAreSafe() {
        let a = DropFile(path: "a.md", name: "a.md", folder: "", size: 10, modified: 100, kind: .markdown)
        let edited = DropFile(path: "a.md", name: "a.md", folder: "", size: 10, modified: 200, kind: .markdown)
        XCTAssertNotEqual(a.cacheKey, edited.cacheKey)
        XCTAssertEqual(a.cacheKey, DropFile(path: "a.md", name: "a.md", folder: "", size: 10, modified: 100, kind: .markdown).cacheKey)
        XCTAssertEqual(DropFile(path: "x", name: "a:b.md", folder: "", size: 1, modified: 1, kind: .markdown).safeName, "a_b.md")
        XCTAssertEqual(DropFile(path: "x", name: ".env", folder: "", size: 1, modified: 1, kind: .other).safeName, "file.env")
    }

    func testSearchMatchesEveryWordInThePath() {
        let listing = MockBoardData.dropListing()
        XCTAssertEqual(listing.matching("").count, listing.files.count)
        XCTAssertEqual(listing.matching("ranking md").map(\.name), ["weekly-ranking-sample-realty.md"])
        XCTAssertEqual(listing.matching("SCREENSHOTS").map(\.kind), [.image])
        XCTAssertTrue(listing.matching("nothing-like-this").isEmpty)
    }

    func testMarkdownBlocks() {
        let blocks = MarkdownBlock.parse("""
        # Weekly check ##

        Checked from **Texas**,
        measurement only.

        | Platform | Count |
        | --- | :---: |
        | Google | 2 of 3 |

        - First
          carries on
        - [ ] Open task
        - [x] Done task
          1. Nested step

        > A note
        > on two lines

        ---
        ```swift
        let a = 1

        print(a)
        ```
        #nospace stays text
        """)
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Weekly check"),
            .paragraph("Checked from **Texas**, measurement only."),
            .table([["Platform", "Count"], ["Google", "2 of 3"]]),
            .listItem(marker: "•", indent: 0, text: "First carries on"),
            .listItem(marker: "☐", indent: 0, text: "Open task"),
            .listItem(marker: "☑", indent: 0, text: "Done task"),
            .listItem(marker: "1.", indent: 1, text: "Nested step"),
            .quote("A note on two lines"),
            .rule,
            .code("let a = 1\n\nprint(a)"),
            .paragraph("#nospace stays text"),
        ])
    }

    func testAnUnclosedCodeBlockKeepsItsText() {
        XCTAssertEqual(MarkdownBlock.parse("Intro\n```\nline one"), [.paragraph("Intro"), .code("line one")])
    }

    func testMockTextFilesExist() {
        for file in MockBoardData.dropListing().files where file.kind == .markdown || file.kind == .text {
            XCTAssertNotNil(MockBoardData.dropText(file.path), file.path)
        }
    }

    private func file(_ path: String, _ modified: Double, _ kind: DropFile.Kind = .image) -> DropFile {
        let name = String(path.split(separator: "/").last!)
        let folder = path.split(separator: "/").dropLast().joined(separator: "/")
        return DropFile(path: path, name: name, folder: folder, size: 1, modified: modified, kind: kind)
    }

    func testBrandFolderThenNameThenOthers() {
        XCTAssertEqual(DropBrand.of(file("Pitch Planner/promo.png", 1)), .pitchPlanner)
        XCTAssertEqual(DropBrand.of(file("nbtx-guide/a.png", 1)), .nbtx)
        XCTAssertEqual(DropBrand.of(file("JL-Agents-Jamie-v2.mp4", 1, .video)), .jl)
        XCTAssertEqual(DropBrand.of(file("NBTX-review-promos/01-weekend-plans.png", 1)), .nbtx)
        XCTAssertEqual(DropBrand.of(file("Touches-Holiday-Reel-v2.mp4", 1, .video)), .touches)
        XCTAssertEqual(DropBrand.of(file("pp-ad-coach-pov.mp4", 1, .video)), .pitchPlanner)
        XCTAssertEqual(DropBrand.of(file("riverside-fc-ep20.mp4", 1, .video)), .riversideFC)
        XCTAssertEqual(DropBrand.of(file("Ship-or-Die-01.png", 1)), .others)
        XCTAssertEqual(DropBrand.of(file("each-thing.md", 1, .markdown)), .others)
        XCTAssertEqual(DropBrand.of(file("Others/Touches-old.png", 1)), .others)       // their folder wins over the name
    }

    func testTypeFilterSortAndCounts() {
        let listing = DropListing(folder: "/Users/x/Drop", files: [
            file("Touches/b.mp4", 30, .video), file("Touches/a.png", 20), file("Touches/notes.md", 10, .markdown),
            file("brief.docx", 40, .other), file("JL-voice.mp3", 5, .audio),
        ])
        XCTAssertEqual(listing.shown(brand: .touches, type: .all, search: "", sort: .newest).map(\.name), ["b.mp4", "a.png", "notes.md"])
        XCTAssertEqual(listing.shown(brand: .touches, type: .all, search: "", sort: .oldest).map(\.name), ["notes.md", "a.png", "b.mp4"])
        XCTAssertEqual(listing.shown(brand: nil, type: .docs, search: "", sort: .name).map(\.name), ["brief.docx", "notes.md"])
        XCTAssertEqual(listing.shown(brand: nil, type: .all, search: "voice", sort: .newest).map(\.name), ["JL-voice.mp3"])
        XCTAssertEqual(listing.brandCounts().map(\.brand), [.touches, .jl, .others])
        XCTAssertEqual(listing.brandCounts().map(\.count), [3, 1, 1])
        XCTAssertEqual(listing.typeCounts(brand: .touches).map(\.type), [.images, .videos, .docs])
    }
}

