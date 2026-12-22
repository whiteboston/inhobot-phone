import Foundation
import InhoBotCore
import Observation

/// Scheduled-job health for the Errors tab. Reads `cron.list` (read-only)
/// from the Gateway the app is connected to.
@MainActor
@Observable
final class OpsModel {
    private(set) var problems: [JobProblem] = []
    private(set) var lastRefreshed: Date?
    private(set) var loadError: String?
    private(set) var isLoading = false
    /// Problem ids already sent to Tech, and ones Jamie hid. Kept across
    /// launches; pruned to problems that still exist on every refresh.
    private(set) var sentToTech: Set<String>
    private(set) var hidden: Set<String>

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let defaults: UserDefaults

    private static let sentKey = "ops.sentToTech"
    private static let hiddenKey = "ops.hiddenProblems"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sentToTech = Set(defaults.stringArray(forKey: Self.sentKey) ?? [])
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
    }

    var visibleProblems: [JobProblem] { problems.filter { !hidden.contains($0.id) } }
    var hiddenProblems: [JobProblem] { problems.filter { hidden.contains($0.id) } }

    func refresh(using service: GatewayChatService) async {
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        let now = Date()
        do {
            let jobs = try await service.cronJobs()
            guard mine == generation else { return }
            let found = JobHealth.problems(in: jobs, now: now)
            problems = found
            lastRefreshed = now
            loadError = nil
            prune(keeping: Set(found.map(\.id)))
        } catch {
            guard mine == generation else { return }
            loadError = "Could not load job status: \(AppModel.describe(error))"
        }
    }

    /// Forget everything shown (switching between mock and live).
    func reset() {
        generation += 1
        problems = []
        lastRefreshed = nil
        loadError = nil
        isLoading = false
    }

    func markSentToTech(_ problem: JobProblem) {
        sentToTech.insert(problem.id)
        save()
    }

    func hide(_ problem: JobProblem) {
        hidden.insert(problem.id)
        save()
    }

    func unhideAll() {
        hidden.removeAll()
        save()
    }

    private func prune(keeping ids: Set<String>) {
        let before = (sentToTech.count, hidden.count)
        sentToTech.formIntersection(ids)
        hidden.formIntersection(ids)
        if before != (sentToTech.count, hidden.count) { save() }
    }

    private func save() {
        defaults.set(sentToTech.sorted(), forKey: Self.sentKey)
        defaults.set(hidden.sorted(), forKey: Self.hiddenKey)
    }
}
