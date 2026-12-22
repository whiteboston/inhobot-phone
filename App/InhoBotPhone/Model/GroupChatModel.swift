import Foundation
import InhoBotCore
import Observation

/// The group chat with Main and Collab. The phone runs the discussion: their message goes to both agents at once, then
/// they answer each other for `turns` turns, or until one has nothing to add. Replies are read from `chat.history`,
/// checked every couple of seconds: that keeps working when the app goes to the background and comes back with a new
/// Gateway connection, since the agents keep thinking on the Mac meanwhile.
@MainActor
@Observable
final class GroupChatModel {
    private(set) var thread = GroupThread()
    /// Agents answering right now, with what they've written so far ("" while thinking).
    private(set) var answering: [String: String] = [:]
    /// Why something didn't go through, under the composer.
    var notice: String?
    var draft = ""
    /// Back-and-forth turns after both answer them.
    var turns: Int {
        didSet { UserDefaults.standard.set(turns, forKey: Self.turnsKey) }
    }

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// The owner wrote again while they were talking: start over with their message once the current replies land.
    @ObservationIgnored private var restart = false
    /// Bumped per discussion and by Stop, so a stopped discussion's cleanup can't touch the next one.
    @ObservationIgnored private var runNumber = 0
    @ObservationIgnored private let file: URL

    private static let turnsKey = "group.turns"
    /// The longest one reply may take before the discussion moves on without it.
    private static let replyTimeout: TimeInterval = 15 * 60

    init() {
        let stored = UserDefaults.standard.object(forKey: Self.turnsKey) as? Int
        turns = stored.map { min(max($0, GroupChat.turnChoices.lowerBound), GroupChat.turnChoices.upperBound) }
            ?? GroupChat.defaultTurns
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        file = folder.appendingPathComponent("group-chat.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(GroupThread.self, from: data) {
            thread = saved
        }
    }

    // MARK: Members

    /// Main and Collab from the roster, when both are on the Gateway.
    var members: [AgentListItem] {
        GroupChat.members.compactMap { id in app?.agents.first { $0.agentId == id && $0.available } }
    }

    var isAvailable: Bool { members.count == GroupChat.members.count }

    func name(_ agentId: String) -> String {
        if agentId == GroupChat.ownerSpeaker { return "You" }
        return app?.agents.first { $0.agentId == agentId }?.displayName ?? agentId.capitalized
    }

    /// The discussion is going (Stop shows instead of Send).
    private(set) var isRunning = false

    var canSend: Bool {
        isAvailable && app?.service != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Their messages

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, isAvailable else { return }
        draft = ""
        notice = nil
        thread.append(GroupEntry(speaker: GroupChat.ownerSpeaker, text: text))
        save()
        if loop == nil {
            isRunning = true
            runNumber += 1
            let run = runNumber
            loop = Task { [weak self] in
                await self?.discuss()
                guard let self, self.runNumber == run else { return }
                self.loop = nil
                self.isRunning = false
            }
        } else {
            restart = true
        }
    }

    /// Stops both agents and the back-and-forth.
    func stop() async {
        loop?.cancel()
        loop = nil
        runNumber += 1
        isRunning = false
        restart = false
        let busy = Array(answering.keys)
        answering = [:]
        guard let service = app?.service else { return }
        for id in busy {
            try? await service.abort(Self.target(id), runId: nil)
        }
    }

    /// Clears the phone's copy and starts both agents' group sessions fresh (OpenClaw's `/new`).
    func clear() async {
        await stop()
        thread = GroupThread()
        save()
        guard let service = app?.service else { return }
        for id in GroupChat.members {
            _ = try? await service.send("/new", to: Self.target(id), idempotencyKey: UUID().uuidString.lowercased())
        }
    }

    // MARK: The discussion

    private func discuss() async {
        repeat {
            restart = false
            // Both answer them at the same time, so neither just follows the other.
            await withTaskGroup(of: Void.self) { group in
                for id in GroupChat.members {
                    group.addTask { await self.ask(id, .answer) }
                }
            }
            var turn = 0
            while turn < turns, !restart, !Task.isCancelled {
                guard let reply = await ask(GroupChat.speaker(forTurn: turn), .react), !GroupChat.isPass(reply) else { break }
                turn += 1
            }
        } while restart && !Task.isCancelled
    }

    /// Sends `agentId` what it hasn't seen and waits for its reply. Returns the reply text (PASS included), or nil.
    @discardableResult
    private func ask(_ agentId: String, _ turn: GroupTurn) async -> String? {
        guard let prompt = thread.prompt(for: agentId, turn: turn, name: name) else { return nil }
        let target = Self.target(agentId)
        let shownUpTo = thread.entries.count
        answering[agentId] = ""
        defer { answering[agentId] = nil }

        // The newest reply before this message, so the new one can be told apart.
        guard let before = await history(target) else { return nil }
        let baseline = before.displayMessages.last { $0.role == .assistant }.map { $0.transcriptId ?? $0.id }
        let key = UUID().uuidString.lowercased()
        var ack: ChatSendAck?
        for attempt in 0..<3 where ack == nil && !Task.isCancelled {
            guard let service = app?.service else {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            do {
                // Same idempotency key on every try: the Gateway never runs it twice.
                ack = try await service.send(prompt, to: target, idempotencyKey: key)
            } catch {
                if attempt == 2 { notice = "\(name(agentId)) didn't get the message: \(AppModel.describe(error))" }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        guard let ack else { return nil }
        thread.markSeen(by: agentId, upTo: shownUpTo)
        save()

        let deadline = Date().addingTimeInterval(Self.replyTimeout)
        var quiet = 0
        while !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(for: .seconds(2))
            guard let page = await history(target, waiting: false) else { continue }
            let live = page.liveRunIds
            let running = live.map { ids in ack.runId.map(ids.contains) ?? !ids.isEmpty } ?? (page.inFlightRun != nil)
            if running {
                if let text = page.inFlightRun?.text, !text.isEmpty { answering[agentId] = text }
                continue
            }
            if let reply = GroupThread.reply(in: page.displayMessages, after: baseline) {
                let id = reply.transcriptId ?? reply.id
                if !GroupChat.isPass(reply.text) || !reply.media.isEmpty, !thread.contains(transcriptId: id) {
                    thread.append(GroupEntry(speaker: agentId, text: reply.text, transcriptId: id, media: reply.media))
                    save()
                }
                return reply.text
            }
            // Ended without a reply (stopped or failed). Give history a moment to catch up first.
            quiet += 1
            if quiet >= 3 {
                notice = "\(name(agentId)) didn't reply."
                return nil
            }
        }
        if !Task.isCancelled { notice = "\(name(agentId)) is taking too long; moved on." }
        return nil
    }

    /// One `chat.history` page, waiting for a connection (the app may be coming back from the background).
    private func history(_ target: ChatTarget, waiting: Bool = true) async -> ChatHistoryPage? {
        for _ in 0..<(waiting ? 15 : 1) {
            if Task.isCancelled { return nil }
            if let service = app?.service, let page = try? await service.history(target, limit: 30) {
                return page
            }
            if waiting { try? await Task.sleep(for: .seconds(2)) }
        }
        if waiting { notice = "Not connected to the Gateway." }
        return nil
    }

    /// Adds replies that finished while the app was closed (the discussion itself doesn't go on then).
    func catchUp() async {
        guard loop == nil, isAvailable, let service = app?.service,
              let lastOwner = thread.entries.last(where: \.isOwner) else { return }
        for id in GroupChat.members {
            guard let page = await service.peekHistory(Self.target(id), limit: 10),
                  let reply = page.displayMessages.last(where: { $0.role == .assistant && (!$0.text.isEmpty || !$0.media.isEmpty) })
            else { continue }
            let transcriptId = reply.transcriptId ?? reply.id
            guard !thread.contains(transcriptId: transcriptId), !GroupChat.isPass(reply.text) || !reply.media.isEmpty,
                  (reply.timestamp ?? .distantPast) > lastOwner.at else { continue }
            thread.append(GroupEntry(speaker: id, text: reply.text, at: reply.timestamp ?? Date(), transcriptId: transcriptId,
                                     media: reply.media))
        }
        save()
    }

    static func target(_ agentId: String) -> ChatTarget {
        ChatTarget(agentId: agentId, sessionKey: GroupChat.sessionKey(agentId: agentId))
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(thread) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
    }
}
