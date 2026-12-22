import Foundation
import InhoBotCore
import Observation

/// Open GitHub PRs and issues from the board: what needs them, what Tech is on, and their answers. Every answer is the
/// board's own owner request; Tech (QA) applies it on GitHub under the usual review rules.
@MainActor
@Observable
final class WorkModel {
    private(set) var work: BoardWork?
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var lastRefreshed: Date?
    /// Sent here, until the board's next read shows it (and all of Mock mode's answers).
    private(set) var sentHere: [String: WorkAnswer] = [:]

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var requestIds: [String: String] = [:]
    /// The board's grouping, kept until the PR list or the board changes (it took ~90 ms and ran on every redraw).
    @ObservationIgnored private var workRevision = 0
    @ObservationIgnored private var groupsMemo: (work: Int, board: Int, value: BoardWorkRules.Groups)?

    private func setWork(_ new: BoardWork?) {
        workRevision += 1
        work = new
    }

    func reset() {
        generation += 1
        setWork(nil)
        loadError = nil
        lastRefreshed = nil
        sentHere = [:]
    }

    // MARK: Reading

    /// The last list this iPhone saw (see `BoardCache`), shown until the board answers.
    func loadCached(app: AppModel) {
        guard work == nil, let saved = app.digest.boardClient?.cachedWork() else { return }
        setWork(saved.work)
        lastRefreshed = saved.savedAt
    }

    /// `withBoard`: also re-read the board (their decisions and answers); Home already does that in its own refresh.
    func refresh(app: AppModel, force: Bool = false, withBoard: Bool = true) async {
        if isLoading && !force { return }   // the read already under way answers this one
        generation += 1
        let mine = generation
        if app.digest.isSample {
            setWork(MockBoardData.work())
            lastRefreshed = Date()
            if app.feed.board == nil { await app.feed.refresh(app: app) }
            return
        }
        guard let client = await app.digest.readyClient() else { return }
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            async let read = client.work(refresh: force)
            if withBoard { await app.feed.refresh(app: app) }
            var fresh = try await read
            // The board reads GitHub in the background; the first read after a restart can still be empty.
            if fresh.isEmpty && fresh.refreshing {
                try? await Task.sleep(for: .seconds(8))
                fresh = try await client.work()
            }
            guard mine == generation else { return }
            setWork(fresh)
            loadError = nil
            lastRefreshed = Date()
            // The board now shows what was sent here.
            if let board = app.feed.board {
                sentHere = sentHere.filter { key, _ in
                    guard let item = fresh.all.first(where: { $0.key == key }) else { return false }
                    return BoardWorkRules.answerState(item, in: board) == nil
                }
            }
        } catch let error as BoardError {
            guard mine == generation else { return }
            if error == .sessionExpired || error == .notSignedIn { await app.digest.refreshSignIn() }
            loadError = DigestModel.describe(error)
        } catch {
            guard mine == generation else { return }
            loadError = error.localizedDescription
        }
    }

    func groups(feed: FeedModel) -> BoardWorkRules.Groups {
        guard let work else { return .init() }
        let board = feed.board   // read so views follow board changes
        var groups: BoardWorkRules.Groups
        if let memo = groupsMemo, memo.work == workRevision, memo.board == feed.boardRevision {
            groups = memo.value
        } else {
            groups = BoardWorkRules.groups(work, board: board)
            groupsMemo = (workRevision, feed.boardRevision, groups)
        }
        let moved = groups.needsYou.filter { sentHere[$0.key] != nil }
        groups.needsYou.removeAll { sentHere[$0.key] != nil }
        groups.waiting = moved + groups.waiting
        return groups
    }

    func needsCount(feed: FeedModel) -> Int { groups(feed: feed).needsYou.count }

    func answerState(_ item: BoardWork.Item, board: BoardSnapshot?) -> WorkAnswer? {
        BoardWorkRules.answerState(item, in: board) ?? sentHere[item.key]
    }

    func mergeCard(_ item: BoardWork.Item, board: BoardSnapshot?) -> BoardCard? {
        board.flatMap { BoardWorkRules.card(for: item, in: $0) }
    }

    // MARK: Answers (each returns the failure, or nil)

    /// "Send to Tech" on a PR: the unblock note, plus theirs if the owner wrote one.
    func sendToTech(_ item: BoardWork.Item, extra: String = "", app: AppModel) async -> String? {
        let note = extra.isEmpty ? BoardWorkRules.unblockNote : BoardWorkRules.unblockNote + " My note: " + extra
        return await send(item, answer: nil, note: note, app: app)
    }

    /// Their note alone, or `go` / `check` / `skip` (issues) with an optional note.
    func send(_ item: BoardWork.Item, answer: String?, note: String, app: AppModel) async -> String? {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer == nil && trimmed.isEmpty { return "Write your note first." }
        let local = WorkAnswer(stage: .waiting, answer: answer, detail: "", sentAt: Date())
        if app.digest.isSample {
            sentHere[item.key] = local
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        let idKey = item.key + "|" + (answer ?? "note") + "|" + trimmed
        let rid = requestIds[idKey] ?? BoardClient.newRequestId()
        requestIds[idKey] = rid
        do {
            try await client.sendWork(key: item.key, answer: answer, note: trimmed, requestId: rid)
            requestIds[idKey] = nil
            sentHere[item.key] = local
            await app.feed.refresh(app: app)
            return nil
        } catch let error as BoardError {
            if error == .sessionExpired { await app.digest.refreshSignIn() }
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    /// Their merge OK on a ready PR: the board's signed approve on this exact version; Tech merges it after its checks.
    func approveMerge(_ item: BoardWork.Item, app: AppModel) async -> String? {
        if app.digest.isSample {
            sentHere[item.key] = WorkAnswer(stage: .waiting, answer: "merge", detail: "", sentAt: Date())
            return nil
        }
        guard let card = mergeCard(item, board: app.feed.board) else {
            return "The board has no merge OK for this PR right now. Pull to refresh."
        }
        if let failure = await app.feed.decide(card, .approve, note: nil, app: app) { return failure }
        sentHere[item.key] = WorkAnswer(stage: .waiting, answer: "merge", detail: "", sentAt: Date())
        return nil
    }
}
