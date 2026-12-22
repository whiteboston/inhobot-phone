import Foundation
import InhoBotCore
import Observation

/// Questions agents ask Jamie in the app's own chats (`ask_user`): shown as
/// cards with buttons in the chat, and as a badge on the Chats tab, so one
/// asked while the owner is elsewhere is not missed. Without this, a question waits
/// unseen until it expires (15 minutes by default).
@MainActor
@Observable
final class QuestionsModel {
    private(set) var pending: [AgentQuestion] = []
    /// Why questions can't be read here (e.g. a missing scope), if so.
    private(set) var unavailable: String?
    /// "You answered: Approve" while the run that asked is still going.
    private(set) var answerNotes: [String: String] = [:] // runId -> note

    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    func attach(to service: GatewayChatService) async {
        eventsTask?.cancel()
        let events = await service.questionEvents()
        eventsTask = Task { [weak self] in
            for await event in events { self?.handle(event) }
        }
    }

    func reset() {
        generation += 1
        eventsTask?.cancel()
        eventsTask = nil
        pending = []
        unavailable = nil
        answerNotes = [:]
    }

    func refresh(using service: GatewayChatService) async {
        generation += 1
        let mine = generation
        do {
            let found = try await service.pendingQuestions()
            guard mine == generation else { return }
            pending = found.sorted { ($0.createdAtMs ?? 0) < ($1.createdAtMs ?? 0) }
            unavailable = nil
        } catch {
            guard mine == generation else { return }
            unavailable = AppModel.describe(error)
        }
    }

    /// Open questions in one chat, oldest first (expired ones dropped).
    func pending(for sessionKey: String?) -> [AgentQuestion] {
        guard let sessionKey else { return [] }
        let now = Date()
        return pending.filter { $0.sessionKey == sessionKey && ($0.expiresAt.map { $0 > now } ?? true) }
    }

    func count(in sessionKeys: Set<String>) -> Int {
        sessionKeys.reduce(0) { $0 + pending(for: $1).count }
    }

    /// Answers a question. Returns the failure reason, or nil.
    func answer(_ question: AgentQuestion, with answers: [String: [String]], using service: GatewayChatService?) async -> String? {
        guard let service else { return "Not connected." }
        do {
            try await service.answer(questionId: question.id, answers: answers)
            remove(question.id)
            if let runId = question.runId {
                let chosen = question.questions.flatMap { item in
                    (answers[item.id] ?? []).map { value in item.options.first { $0.answerValue == value }?.label ?? value }
                }
                answerNotes[runId] = "You answered: " + chosen.joined(separator: ", ")
            }
            return nil
        } catch {
            return AppModel.describe(error)
        }
    }

    func skip(_ question: AgentQuestion, using service: GatewayChatService?) async -> String? {
        guard let service else { return "Not connected." }
        do {
            try await service.skip(questionId: question.id)
            remove(question.id)
            if let runId = question.runId { answerNotes[runId] = "You skipped the question." }
            return nil
        } catch {
            return AppModel.describe(error)
        }
    }

    private func handle(_ event: QuestionEvent) {
        switch event {
        case .requested(let question):
            guard question.isPending else { return }
            remove(question.id)
            pending.append(question)
        case .resolved(let resolved):
            remove(resolved.id)
        }
    }

    private func remove(_ id: String) {
        pending.removeAll { $0.id == id }
    }
}
