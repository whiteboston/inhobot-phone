import Foundation
import InhoBotCore
import Observation

/// The Inbox tab: everything waiting on Jamie's reply, from the Ops board's
/// `GET /api/inbox` (live) or sample data (mock mode).
///
/// - Send reply goes through the board's own signed Send: Support sends the
///   exact text once, after its own checks.
/// - Close, spam and trash go to Support as their one-line Slack command with
///   the item's send code ("spam K7Q2MX"). Without a code, Close uses the
///   board's own Done.
/// - Request change asks Support for a new draft; the board then shows it.
@MainActor
@Observable
final class InboxModel {
    struct Failure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// Something the owner did here that the board may not reflect yet.
    struct LocalAction: Equatable {
        enum Kind: Equatable {
            case sent, closed, spam, trash
            /// A new draft was asked for; `draft` is the one the owner saw then.
            case changeAsked(draft: String)
        }
        let kind: Kind
        let at: Date
        /// Support's session and its message count when the command went.
        let supportMessageIndex: Int?

        var label: String {
            switch kind {
            case .sent: return "Sent: Support sends it within a minute"
            case .closed: return "Closed"
            case .spam: return "Asked Support to mark it spam"
            case .trash: return "Asked Support to move it to trash"
            case .changeAsked: return "Asked Support for a new draft"
            }
        }

        /// Gone from the list until the board drops it.
        var hidesEntry: Bool {
            if case .changeAsked = kind { return false }
            return true
        }
    }

    private(set) var inbox: BoardInbox?
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var lastRefreshed: Date?
    private(set) var actions: [String: LocalAction] = [:]
    @ObservationIgnored private(set) var supportChat: ChatViewModel?
    @ObservationIgnored private var generation = 0
    /// Mock mode's sample inbox, changed by their actions.
    @ObservationIgnored private var sample: BoardInbox?

    /// Alert ids already sent to Tech (kept across launches, pruned to the
    /// alerts the board still lists).
    private(set) var alertsSentToTech: Set<String> = Set(UserDefaults.standard.stringArray(forKey: InboxModel.alertsSentKey) ?? [])
    private static let alertsSentKey = "inbox.alertsSentToTech"

    var waiting: [InboxEntry] {
        (inbox?.replyEntries ?? []).filter { !(actions[$0.id]?.hidesEntry ?? false) }
    }

    /// Pitch Planner health checks and Sentry errors, for the Errors tab.
    var alerts: [InboxEntry] {
        (inbox?.alerts ?? []).filter { !(actions[$0.id]?.hidesEntry ?? false) }
    }

    /// Errors tab badge: alerts not yet sent to Tech.
    var alertBadgeCount: Int { alerts.filter { !alertsSentToTech.contains($0.id) }.count }

    func markAlertSentToTech(_ entry: InboxEntry) {
        alertsSentToTech.insert(entry.id)
        UserDefaults.standard.set(alertsSentToTech.sorted(), forKey: Self.alertsSentKey)
    }

    /// Things the owner acted on that the board still lists (Support is on it).
    var working: [InboxEntry] {
        (inbox?.replyEntries ?? []).filter { actions[$0.id]?.hidesEntry ?? false }
    }

    var badgeCount: Int { waiting.count }

    func entry(id: String) -> InboxEntry? {
        inbox?.entries.first { $0.id == id }
    }

    func reset() {
        generation += 1
        inbox = nil
        sample = nil
        loadError = nil
        lastRefreshed = nil
        actions = [:]
        supportChat = nil
    }

    func refresh(app: AppModel) async {
        let digest = app.digest
        if digest.signIn == .unknown { await digest.refreshSignIn() }
        generation += 1
        let mine = generation
        if digest.isSample {
            if sample == nil { sample = MockBoardData.inbox() }
            apply(sample!)
            return
        }
        guard let client = await digest.readyClient() else {
            if digest.signIn == .signedOut { inbox = nil }
            return
        }
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let fresh = try await client.inbox()
            guard mine == generation else { return }
            apply(fresh)
        } catch let error as BoardError {
            guard mine == generation else { return }
            if error == .sessionExpired || error == .notSignedIn { await digest.refreshSignIn() }
            loadError = DigestModel.describe(error)
        } catch {
            guard mine == generation else { return }
            loadError = error.localizedDescription
        }
    }

    private func apply(_ fresh: BoardInbox) {
        inbox = fresh
        lastRefreshed = Date()
        loadError = nil
        let ids = Set(fresh.entries.map(\.id))
        let alertIds = Set(fresh.alerts.map(\.id))
        if !alertsSentToTech.isSubset(of: alertIds) {
            alertsSentToTech.formIntersection(alertIds)
            UserDefaults.standard.set(alertsSentToTech.sorted(), forKey: Self.alertsSentKey)
        }
        // Done ones the board no longer lists; a new draft once it shows.
        actions = actions.filter { id, action in
            guard ids.contains(id) else { return false }
            if case .changeAsked(let old) = action.kind, let now = fresh.entries.first(where: { $0.id == id })?.draft, now != old {
                return false
            }
            return true
        }
    }

    // MARK: Actions (each returns the failure reason, or nil)

    func send(_ entry: InboxEntry, text: String, app: AppModel) async -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "The reply is empty." }
        if app.digest.isSample {
            removeFromSample(entry)
            actions[entry.id] = LocalAction(kind: .sent, at: Date(), supportMessageIndex: nil)
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        do {
            try await client.sendReply(to: entry, text: text)
            actions[entry.id] = LocalAction(kind: .sent, at: Date(), supportMessageIndex: nil)
            await refresh(app: app)
            return nil
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    func close(_ entry: InboxEntry, app: AppModel) async -> String? {
        if let command = InboxCommand.close.text(for: entry) {
            return await askSupport(command, about: entry, kind: .closed, app: app)
        }
        // No send code (never posted to Slack): the board's own Done.
        if app.digest.isSample {
            removeFromSample(entry)
            actions[entry.id] = LocalAction(kind: .closed, at: Date(), supportMessageIndex: nil)
            return nil
        }
        guard let client = app.digest.boardClient else { return "Sign in to the Ops board first." }
        do {
            try await client.park(entry)
            actions[entry.id] = LocalAction(kind: .closed, at: Date(), supportMessageIndex: nil)
            await refresh(app: app)
            return nil
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    func spam(_ entry: InboxEntry, app: AppModel) async -> String? {
        guard let command = InboxCommand.spam.text(for: entry) else { return "Only emails with a send code can be marked spam." }
        return await askSupport(command, about: entry, kind: .spam, app: app)
    }

    func trash(_ entry: InboxEntry, app: AppModel) async -> String? {
        guard let command = InboxCommand.trash.text(for: entry) else { return "Only emails with a send code can go to trash." }
        return await askSupport(command, about: entry, kind: .trash, app: app)
    }

    func requestChange(_ entry: InboxEntry, note: String, app: AppModel) async -> String? {
        guard !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "Say what should change." }
        return await askSupport(InboxCommand.changeRequest(for: entry, note: note), about: entry,
                                kind: .changeAsked(draft: entry.draft), app: app)
    }

    private func askSupport(_ text: String, about entry: InboxEntry, kind: LocalAction.Kind, app: AppModel) async -> String? {
        let model: ChatViewModel
        switch await app.supportChat() {
        case .success(let chat): model = chat
        case .failure(let failure): return failure.message
        }
        let index = model.messages.count
        if let failure = await model.send(text: text) { return failure }
        supportChat = model
        actions[entry.id] = LocalAction(kind: kind, at: Date(), supportMessageIndex: index)
        if app.digest.isSample {
            if case .changeAsked = kind { reviseSample(entry) } else { removeFromSample(entry) }
        } else {
            followUp(entry.id, app: app)
        }
        return nil
    }

    /// Re-reads the board a few times while Support works, so a closed or
    /// re-drafted item updates without a pull to refresh.
    private func followUp(_ entryId: String, app: AppModel) {
        Task { [weak self] in
            for seconds in [10, 20, 30, 60, 90] {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, self.actions[entryId] != nil else { return }
                await self.refresh(app: app)
            }
        }
    }

    /// Mock mode: a stand-in new draft, a moment after the request.
    private func reviseSample(_ entry: InboxEntry) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, var current = self.sample else { return }
            switch entry {
            case .message(let m):
                if let i = current.messages.firstIndex(where: { $0.id == m.id }) { current.messages[i].draft += "\n\n(Mock mode: a revised draft.)" }
            case .social(let s):
                if let i = current.social.firstIndex(where: { $0.id == s.id }) { current.social[i].draft += " (revised)" }
            }
            self.sample = current
            self.apply(current)
        }
    }

    /// Support's replies since the command about this entry.
    func supportReplies(for entryId: String) -> [ChatMessage] {
        guard let action = actions[entryId], let index = action.supportMessageIndex, let chat = supportChat else { return [] }
        let messages = chat.messages
        guard index < messages.count else { return [] }
        return messages[index...].filter { $0.role == .assistant && !$0.text.isEmpty }
    }

    private func removeFromSample(_ entry: InboxEntry) {
        guard var current = sample else { return }
        switch entry {
        case .message(let m): current.messages.removeAll { $0.id == m.id }
        case .social(let s): current.social.removeAll { $0.id == s.id }
        }
        sample = current
        inbox = current
    }
}
