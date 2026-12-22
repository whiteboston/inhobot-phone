import Foundation
import InhoBotCore
import Observation

/// A message typed on the phone that the Gateway has not confirmed in history yet.
struct PendingMessage: Identifiable, Equatable {
    enum Status: Equatable {
        case sending
        case accepted(runId: String?)
        case failed(String)
    }

    /// The `chat.send` idempotency key; reused verbatim on retry.
    let id: String
    let text: String
    var status: Status
    /// The agent message this one answers (its transcript id and text).
    var replyToId: String? = nil
    var replyPreview: String? = nil
    var photos: [DraftPhoto] = []
}

/// One continuous chat with one agent, in the app's own session for it.
@MainActor
@Observable
final class ChatViewModel {
    let item: AgentListItem

    private(set) var messages: [ChatMessage] = []
    private(set) var pending: [PendingMessage] = []
    private(set) var liveRuns: [LiveRun] = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    var draft = ""
    /// The agent message the next send replies to (swipe right on it).
    var replyingTo: ChatMessage?
    /// The Feed card the next send is about (a swipe on the card).
    var aboutCard: CardReference?
    /// Photos to send with the next message.
    private(set) var photos: [DraftPhoto] = []
    private(set) var isPreparingPhotos = false
    /// Why the last Stop or photo didn't work, shown under the composer.
    var composerNotice: String?

    @ObservationIgnored private var service: GatewayChatService?
    @ObservationIgnored private var assembler = ChatRunAssembler()
    @ObservationIgnored private var sessionId: String?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var isVisible = false
    /// Bumped per `reload()`; an older page that lands late is ignored.
    @ObservationIgnored private var reloadGeneration = 0

    init(item: AgentListItem) {
        self.item = item
    }

    var target: ChatTarget? {
        item.sessionKey.map { ChatTarget(agentId: item.agentId, sessionKey: $0) }
    }

    var canSend: Bool {
        target != nil && service != nil && !isPreparingPhotos
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty)
    }

    /// An agent run is going (Stop shows instead of Send when nothing is typed).
    var isWorking: Bool { liveRuns.contains { !$0.isTerminal } }

    /// A reply from history that its live run shows instead (one bubble per reply).
    func isFolded(_ message: ChatMessage) -> Bool {
        guard message.role == .assistant, let runId = message.runId else { return false }
        return liveRuns.contains { $0.runId == runId && (!$0.isTerminal || $0.phase == .final) }
    }

    /// Every earlier note of a live reply: the ones already saved in history, then any seen only live. The text
    /// it is writing now isn't one of them.
    func steps(for run: LiveRun) -> [String] {
        var steps: [String] = []
        if let saved = messages.last(where: { $0.role == .assistant && $0.runId == run.runId }) {
            steps = saved.steps + [saved.text]
        }
        for step in run.steps.map(ChatMessage.hidingMediaLines) where !step.isEmpty && !steps.contains(step) { steps.append(step) }
        let current = run.shownText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty { steps.removeAll { $0.trimmingCharacters(in: .whitespacesAndNewlines) == current } }
        return steps
    }

    static let quickReplies = ["Approve", "Yes, go ahead", "No"]

    // MARK: Service binding

    func attach(to service: GatewayChatService) async {
        detachTasks()
        self.service = service
        let events = await service.chatEvents()
        eventsTask = Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }
        let reconnects = await service.reconnects()
        reconnectTask = Task { [weak self] in
            for await _ in reconnects {
                await self?.reload()
            }
        }
        if isVisible { await appear() }
    }

    func detach() async {
        detachTasks()
        if let service, let target { await service.close(target) }
        service = nil
    }

    private func detachTasks() {
        eventsTask?.cancel()
        reconnectTask?.cancel()
        eventsTask = nil
        reconnectTask = nil
    }

    // MARK: Screen lifecycle

    func appear() async {
        isVisible = true
        guard let service, let target else { return }
        do {
            try await service.open(target)
        } catch {
            loadError = AppModel.describe(error)
        }
        await reload()
    }

    func disappear() async {
        isVisible = false
        if let service, let target { await service.close(target) }
    }

    /// Replaces local rows with the authoritative `chat.history` projection and
    /// adopts an in-flight run (clients.md, "Recover state after reconnect").
    ///
    /// Only runs and echoes that existed before the request went out can be
    /// retired by its page: anything newer may not be in that page yet.
    func reload() async {
        guard let service, let target else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        let runsBefore = Set(assembler.runs(forSession: target.sessionKey).map(\.runId))
        let pendingBefore = Set(pending.map(\.id))
        isLoading = true
        let page: ChatHistoryPage
        do {
            page = try await service.history(target)
        } catch {
            guard generation == reloadGeneration else { return }
            isLoading = false
            loadError = AppModel.describe(error)
            return
        }
        guard generation == reloadGeneration else { return }
        isLoading = false
        sessionId = page.sessionId
        messages = page.displayMessages
        loadError = nil
        if let inFlight = page.inFlightRun {
            assembler.adopt(inFlight, sessionKey: target.sessionKey)
        }
        let live = page.liveRunIds

        for run in assembler.runs(forSession: target.sessionKey) where runsBefore.contains(run.runId) {
            switch run.phase {
            case .final:
                // The reply is in history now.
                retire(runId: run.runId)
            case .aborted, .failed:
                // Keep the notice until dismissed or the next send; its prompt is in history.
                pending.removeAll { pendingBefore.contains($0.id) && $0.status == .accepted(runId: run.runId) }
            case .starting, .streaming:
                // Ended while we were not listening (lost events, reconnect).
                if let live, !live.contains(run.runId) { retire(runId: run.runId) }
            }
        }
        // Echoes whose run we never saw: drop them once the Gateway says it is over.
        if let live {
            pending.removeAll { message in
                guard pendingBefore.contains(message.id), case .accepted(let runId) = message.status else { return false }
                guard let runId else { return live.isEmpty }
                return assembler.runs[runId] == nil && !live.contains(runId)
            }
        }
        refreshLiveRuns()
    }

    private func retire(runId: String) {
        assembler.remove(runId: runId)
        pending.removeAll { $0.status == .accepted(runId: runId) }
    }

    /// Hides a stopped or failed run notice.
    func dismiss(_ run: LiveRun) {
        guard run.isTerminal else { return }
        retire(runId: run.runId)
        refreshLiveRuns()
    }

    // MARK: Sending

    var isAttached: Bool { service != nil }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !photos.isEmpty else { return }
        draft = ""
        let reply = replyingTo
        let attached = photos
        let card = aboutCard
        replyingTo = nil
        aboutCard = nil
        photos = []
        await send(text: card?.message(note: text) ?? text, replyingTo: reply, photos: attached)
    }

    /// One of the quick answers, as a reply to the message being answered.
    func sendQuickReply(_ text: String) async {
        let reply = replyingTo
        replyingTo = nil
        await send(text: text, replyingTo: reply, photos: [])
    }

    func startReply(to message: ChatMessage) {
        guard message.transcriptId != nil else { return }
        aboutCard = nil
        replyingTo = message
    }

    /// Their note about a Feed card. What the owner already typed here stays.
    func startNote(about card: CardReference) {
        replyingTo = nil
        aboutCard = card
    }

    // MARK: Photos

    /// Shrinks picked images to the Gateway's limit and adds them to the draft.
    func addPhotos(_ items: [Data]) async {
        guard !items.isEmpty else { return }
        isPreparingPhotos = true
        defer { isPreparingPhotos = false }
        let limit = await service?.attachmentPolicy()?.maxImageBytes
        let start = photos.count
        let prepared = await Task.detached(priority: .userInitiated) {
            items.enumerated().map { PhotoPrep.prepare($0.element, maxBytes: limit, index: start + $0.offset) }
        }.value
        photos.append(contentsOf: prepared.compactMap { $0 }.prefix(max(0, 4 - photos.count)))
        if prepared.contains(where: { $0 == nil }) { composerNotice = "One photo couldn't be read." }
    }

    func removePhoto(_ photo: DraftPhoto) {
        photos.removeAll { $0.id == photo.id }
    }

    // MARK: New chat

    /// OpenClaw's `/new`: archives this chat on the Mac and starts a fresh one under the same key. History is read
    /// again once the Gateway has switched, so the next message goes to the new chat.
    func startNewChat() async {
        guard await send(text: "/new") == nil else { return }
        for delay in [1.5, 3.0] {
            try? await Task.sleep(for: .seconds(delay))
            await reload()
            scrollToBottomRequest += 1      // the list just got shorter: don't leave the view past its end
        }
    }

    /// Bumped when the chat view should jump to the newest message without waiting for a new row.
    var scrollToBottomRequest = 0

    // MARK: Stop

    /// Stops the agent's current reply (`chat.abort`).
    func stop() async {
        guard let service, let target else { return }
        let runId = liveRuns.last { !$0.isTerminal }?.runId
        do {
            try await service.abort(target, runId: runId)
            composerNotice = nil
        } catch {
            composerNotice = "Couldn't stop: \(AppModel.describe(error))"
        }
    }

    /// Sends `text` as if typed here (the Errors tab's "Send to Tech" uses
    /// it, so the message and the reply show in that chat). Returns the
    /// failure reason, or nil once the Gateway accepted it.
    @discardableResult
    func send(text: String) async -> String? {
        await send(text: text, replyingTo: nil, photos: [])
    }

    @discardableResult
    private func send(text: String, replyingTo reply: ChatMessage?, photos attached: [DraftPhoto]) async -> String? {
        composerNotice = nil
        if let target {
            for run in assembler.runs(forSession: target.sessionKey) where run.endedAbnormally {
                retire(runId: run.runId)
            }
            refreshLiveRuns()
        }
        let message = PendingMessage(id: UUID().uuidString.lowercased(), text: text, status: .sending,
                                     replyToId: reply?.transcriptId, replyPreview: reply?.text, photos: attached)
        pending.append(message)
        await deliver(message)
        if case .failed(let reason) = pending.first(where: { $0.id == message.id })?.status { return reason }
        return nil
    }

    func retry(_ message: PendingMessage) async {
        guard let index = pending.firstIndex(where: { $0.id == message.id }) else { return }
        pending[index].status = .sending
        await deliver(pending[index])
    }

    func discard(_ message: PendingMessage) {
        pending.removeAll { $0.id == message.id }
    }

    private func deliver(_ message: PendingMessage) async {
        guard let service, let target else {
            update(message.id, .failed("Not connected."))
            return
        }
        do {
            let ack = try await service.send(item.outgoing(message.text), to: target, idempotencyKey: message.id, sessionId: sessionId,
                                             replyToId: message.replyToId, attachments: message.photos.map(\.attachment))
            update(message.id, .accepted(runId: ack.runId))
        } catch {
            // Keep the same idempotency key: a retry can never run the turn twice.
            update(message.id, .failed(AppModel.describe(error)))
        }
    }

    private func update(_ id: String, _ status: PendingMessage.Status) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[index].status = status
    }

    // MARK: Live events

    private func handle(_ event: ChatEvent) {
        guard let target, event.sessionKey == target.sessionKey else { return }
        // In `global` scope every agent shares one session key; the agent id tells them apart.
        if let agentId = event.agentId, agentId != target.agentId { return }
        guard let run = assembler.apply(event) else { return }
        refreshLiveRuns()
        if run.isTerminal {
            Task { await self.reload() }
        }
    }

    private func refreshLiveRuns() {
        guard let target else {
            liveRuns = []
            return
        }
        liveRuns = assembler.runs(forSession: target.sessionKey)
    }
}
