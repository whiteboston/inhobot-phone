import CryptoKit
import Foundation
import InhoBotCore
import Observation

/// The Feed tab's board data: owner asks, things ready for review, the sales
/// batch and leads who wrote back, read from the board (live) or sample data
/// (mock). Actions are the board's own buttons; the board re-checks each one.
@MainActor
@Observable
final class FeedModel {
    private(set) var board: BoardSnapshot?
    private(set) var sales: BoardSales?
    /// Agents' asks (`/api/asks`): empty when the board is older than that.
    private(set) var askList: [AgentAsk] = []
    private(set) var resultList: [AgentAskResult] = []
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var lastRefreshed: Date?
    /// Done here, still listed until the board's next answer drops it.
    private(set) var handled: [String: String] = [:]   // id -> what the owner did

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requestIds: [String: String] = [:]
    @ObservationIgnored private var assets: [String: Data] = [:]
    /// Worked out once per board read, not on every redraw (the tab badges re-walked the whole
    /// board each time anything on screen changed, and the Chats tab stuttered).
    @ObservationIgnored private var boardReviews: [BoardCard] = []
    @ObservationIgnored private var boardAsks: [OwnerAsk] = []
    /// Their send-backs and post messages, worked out once per board read.
    @ObservationIgnored private var boardChanges: [ChangeRequest] = []
    /// Mock mode: messages the owner sent (the sample data has no server to keep them).
    private var sampleSent: [ChangeRequest] = []
    /// Goes up with every new board, so others can keep what they worked out from it (`WorkModel.groups`).
    @ObservationIgnored private(set) var boardRevision = 0
    /// Mock mode: what the owner acted on (the sample data has no server to change).
    private var sampleHidden: Set<String> = []

    var today: String { DayDigestPresentation.dayString(Date()) }

    /// Agents' approvals and decisions waiting on them; one leaves as soon as the owner answers it.
    var agentAsks: [AgentAsk] {
        askList.filter { handled[$0.id] == nil && !sampleHidden.contains($0.id) }
    }

    /// What their taps started on the Mac (the NBTX newsletter's save to Resend), until the owner taps OK.
    var askResults: [AgentAskResult] {
        resultList.filter { handled["result|" + $0.id] == nil && !sampleHidden.contains("result|" + $0.id) }
    }

    /// While one is still running, the Feed checks back every few seconds.
    var hasRunningResult: Bool { askResults.contains { $0.state == .running } }

    var asks: [OwnerAsk] {
        guard board != nil else { return [] }   // read so views follow board changes
        return boardAsks.filter { handled[$0.key] == nil && !sampleHidden.contains($0.key) }
    }

    /// The board card an ask is about, when the board still has it.
    func card(_ id: String?) -> BoardCard? {
        guard let id, let board else { return nil }
        return board.cards.first { $0.id == id }
    }

    var reviews: [BoardCard] {
        guard board != nil else { return [] }
        return boardReviews.filter { handled[$0.id] == nil && !sampleHidden.contains($0.id) }
    }

    private func setBoard(_ new: BoardSnapshot?) {
        boardReviews = new.map(BoardFeedRules.readyForReview) ?? []
        boardAsks = new.map { BoardFeedRules.ownerAsks($0) } ?? []
        boardChanges = new.map(ChangeRequests.all) ?? []
        boardRevision += 1
        board = new
    }

    /// Every change the owner asked for (send-backs and messages on a post), with the agent's answer,
    /// newest first, so the owner can see what the owner already asked and whether it was done.
    var changes: [ChangeRequest] {
        guard board != nil else { return [] }
        return (sampleSent + boardChanges).sorted { $0.askedAt != $1.askedAt ? $0.askedAt > $1.askedAt : $0.id < $1.id }
    }

    var openChangeCount: Int { changes.filter(\.status.isOpen).count }

    func card(_ slot: String) -> BoardCard? { board?.cards.first { $0.id == slot } }

    /// The board takes a message only on a post it still lists that hasn't gone out (its drawer's rule).
    func canMessage(_ slot: String) -> Bool {
        guard let card = card(slot) else { return false }
        return card.kind != "content" || !["published", "live"].contains(BoardFeedRules.contentStatus(card))
    }

    var pendingSales: [BoardSales.Email] {
        guard let sales, sales.available, sales.isFinalBatch, handled["sales"] == nil else { return [] }
        return sales.pending.filter { !sampleHidden.contains($0.key) }
    }

    var approvedSales: [String] {
        let sampleApproved = (sales?.pending ?? []).map(\.key).filter { sampleHidden.contains($0) }
        return ((sales?.approvedWaiting ?? []) + sampleApproved).filter { !sampleHidden.contains("withdrawn|" + $0) }
    }

    /// Feed tab badge: board items waiting on their (agent questions badge Chats).
    var badgeCount: Int { agentAsks.count + asks.count + reviews.count + (pendingSales.isEmpty ? 0 : 1) }

    func reset() {
        generation += 1
        setBoard(nil)
        sales = nil
        askList = []
        resultList = []
        loadError = nil
        lastRefreshed = nil
        handled = [:]
        assets = [:]
        sampleHidden = []
        sampleSent = []
    }

    /// The board's last cards on this iPhone (see `BoardCache`), shown until the board answers. The sales batch is
    /// never saved, so it waits for the fresh read.
    func loadCached(app: AppModel) {
        guard board == nil, let saved = app.digest.boardClient?.cachedBoard() else { return }
        setBoard(saved.board)
        lastRefreshed = saved.savedAt
    }

    func refresh(app: AppModel) async {
        generation += 1
        let mine = generation
        if app.digest.isSample {
            setBoard(MockFeedData.board(today: today))
            sales = MockFeedData.sales()
            let sample = MockFeedData.agentAsks(today: today)
            askList = sample.asks
            resultList = sample.results
            lastRefreshed = Date()
            return
        }
        guard let client = await app.digest.readyClient() else { return }
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            async let boardRead = client.board()
            async let salesRead = client.sales()
            async let asksRead = client.agentAsks()
            let (freshBoard, freshSales) = try await (boardRead, salesRead)
            let freshAsks = try? await asksRead     // an older board has no asks yet: the rest of the Feed still loads
            guard mine == generation else { return }
            setBoard(freshBoard)
            sales = freshSales
            askList = freshAsks?.asks ?? []
            resultList = freshAsks?.results ?? []
            handled = [:]
            loadError = nil
            lastRefreshed = Date()
        } catch let error as BoardError {
            guard mine == generation else { return }
            if error == .sessionExpired || error == .notSignedIn { await app.digest.refreshSignIn() }
            loadError = DigestModel.describe(error)
        } catch {
            guard mine == generation else { return }
            loadError = error.localizedDescription
        }
    }

    // MARK: Actions (each returns the failure, or nil)

    func answer(_ ask: OwnerAsk, choice: OwnerAsk.Choice, app: AppModel) async -> String? {
        await act(key: ask.key, done: "You chose “\(choice.label)”", app: app, sample: ask.key) { client, rid in
            try await client.answer(ask, with: choice.answer, requestId: rid)
        }
    }

    /// Their one tap on an agent's ask: the board saves it as their signed receipt and wakes the agent.
    func answer(_ ask: AgentAsk, option: String, app: AppModel) async -> String? {
        await act(key: "\(ask.id)|\(ask.version)|\(option)", done: "You chose “\(option)”", app: app, sample: ask.id) { client, rid in
            try await client.answer(ask, option: option, requestId: rid)
        }
    }

    /// Their OK on a finished result.
    func dismiss(_ result: AgentAskResult, app: AppModel) async -> String? {
        await act(key: "result|" + result.id, done: "OK", app: app, sample: "result|" + result.id) { client, _ in
            try await client.dismiss(result)
        }
    }

    func authorize(_ ask: OwnerAsk, app: AppModel) async -> String? {
        await act(key: ask.key, done: "Authorized", app: app, sample: ask.key) { client, rid in
            try await client.authorize(ask, requestId: rid)
        }
    }

    func decide(_ card: BoardCard, _ choice: BoardClient.Decision, note: String?, app: AppModel) async -> String? {
        let supersedes = board.map { BoardFeedRules.supersedes(card, in: $0) } ?? []
        let done = choice == .approve ? "Approved" : choice == .changes ? "Sent back" : "On hold"
        return await act(key: card.id + "|" + choice.rawValue + "|" + card.approvalIdentity, done: done, app: app, sample: card.id,
                         handledKey: card.id) { client, rid in
            try await client.decide(card, choice, note: note, supersedes: supersedes, requestId: rid)
        }
    }

    /// Discard a post: it never goes out and its slot stays empty (`BoardClient.discard`).
    func discard(_ card: BoardCard, app: AppModel) async -> String? {
        let supersedes = board.map { BoardFeedRules.supersedes(card, in: $0) } ?? []
        return await act(key: card.id + "|discard|" + card.approvalIdentity, done: "Discarded", app: app, sample: card.id,
                         handledKey: card.id) { client, rid in
            try await client.discard(card, supersedes: supersedes, requestId: rid)
        }
    }

    func approveSales(app: AppModel) async -> String? {
        let emails = pendingSales
        guard !emails.isEmpty else { return "Nothing to approve." }
        if app.digest.isSample {
            emails.forEach { sampleHidden.insert($0.key) }
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        do {
            _ = try await client.approveSales(emails)
            handled["sales"] = "Approved"
            await refresh(app: app)
            return nil
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    func withdrawSales(app: AppModel) async -> String? {
        let keys = approvedSales
        guard !keys.isEmpty else { return "Nothing to withdraw." }
        if app.digest.isSample {
            keys.forEach { sampleHidden.insert("withdrawn|" + $0) }
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        do {
            _ = try await client.withdrawSales(keys: keys)
            await refresh(app: app)
            return nil
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    /// A preview image through their board sign-in (nil in mock mode).
    /// A review video, downloaded once with their sign-in and kept in Caches for two days, so it plays at once the
    /// next time. Throws a message the owner can read.
    func video(_ card: BoardCard, app: AppModel) async throws -> URL {
        guard let path = card.localVideoURL else { throw VideoError("This item has no video on the board.") }
        guard !app.digest.isSample else { throw VideoError("Videos play from the board in Live mode. Mock mode has none.") }
        guard let client = app.digest.boardClient else { throw VideoError("Sign in to the Ops board first.") }
        let folder = URL.cachesDirectory.appending(path: "ReviewVideos", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: name + ".mp4")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        Self.pruneVideos(in: folder)
        do {
            try await client.downloadVideo(path, to: file)
        } catch let error as BoardError {
            throw VideoError(DigestModel.describe(error))
        }
        return file
    }

    struct VideoError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static func pruneVideos(in folder: URL) {
        let old = Date().addingTimeInterval(-2 * 86_400)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < old { try? FileManager.default.removeItem(at: file) }
        }
    }

    func asset(_ path: String, app: AppModel) async -> Data? {
        if let cached = assets[path] { return cached }
        if app.digest.isSample {
            let sample = MockMedia.postPreview(path: path)
            assets[path] = sample
            return sample
        }
        guard let client = app.digest.boardClient,
              let data = try? await client.asset(path: path) else { return nil }
        assets[path] = data
        return data
    }

    /// Their message to the agent about one post (the board drawer's "Messages with the agent"): what to change.
    /// The agent's answer comes back on the same post, here and on the board.
    func sendMessage(slot: String, note: String, app: AppModel) async -> String? {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Write what should change first." }
        if app.digest.isSample {
            let card = card(slot)
            sampleSent.append(ChangeRequest(id: "sample-" + UUID().uuidString, slot: slot, kind: .message, item: card?.item ?? "",
                                            brand: card?.brand ?? "", text: text, askedAt: Date(), status: .waiting,
                                            version: card?.version ?? ""))
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        let key = "message|" + slot + "|" + text
        let rid = requestIds[key] ?? BoardClient.newRequestId()
        requestIds[key] = rid
        do {
            try await client.message(card: slot, note: text, requestId: rid)
            requestIds[key] = nil
            await refresh(app: app)
            return nil
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    /// One action through the board. The request id is reused on a retry, so
    /// the board saves it once.
    private func act(key: String, done: String, app: AppModel, sample: String, handledKey: String? = nil,
                     _ work: (BoardClient, String) async throws -> Void) async -> String? {
        if app.digest.isSample {
            sampleHidden.insert(sample)
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        let rid = requestIds[key] ?? BoardClient.newRequestId()
        requestIds[key] = rid
        do {
            try await work(client, rid)
            requestIds[key] = nil
            handled[handledKey ?? sample] = done
            await refresh(app: app)
            return nil
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }
}
