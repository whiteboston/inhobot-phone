import Foundation
import InhoBotCore
import Observation

/// Agents' reports (More > Reports) and problems (Errors), from the board. Reports never alert them; a blue dot marks
/// the ones the owner has not opened. What the owner opened and what the owner sent to Tech is kept on the phone.
@MainActor
@Observable
final class ReportsModel {
    private(set) var posts: AgentPosts?
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var lastRefreshed: Date?
    private(set) var opened: Set<String>
    private(set) var sentToTech: Set<String>

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var texts: [String: String] = [:]
    private static let openedKey = "reportsOpened.v1", sentKey = "problemsSentToTech.v1"

    init() {
        opened = Set(UserDefaults.standard.stringArray(forKey: Self.openedKey) ?? [])
        sentToTech = Set(UserDefaults.standard.stringArray(forKey: Self.sentKey) ?? [])
    }

    var reports: [AgentPost] { posts?.reports ?? [] }
    var problems: [AgentPost] { posts?.problems ?? [] }
    var newReports: Int { reports.filter { !opened.contains($0.id) }.count }
    /// Errors badge: problems nobody is on yet, or that Tech says need them.
    var problemCount: Int { problems.filter { !sentToTech.contains($0.id) && isHers($0.id, status: $0.techStatus) }.count }

    /// What Tech, which picks errors up by itself, is doing about one.
    func tech(_ id: String) -> TechNote? { posts?.tech?[id] }

    func isHers(_ id: String, status: String? = nil) -> Bool {
        let now = tech(id)?.status ?? status ?? ""
        return now.isEmpty || now == "needs_owner"
    }

    func reset() {
        generation += 1
        posts = nil
        texts = [:]
        loadError = nil
        lastRefreshed = nil
    }

    func refresh(app: AppModel) async {
        generation += 1
        let mine = generation
        if app.digest.isSample {
            posts = AgentPosts.sample
            lastRefreshed = Date()
            return
        }
        guard let client = await app.digest.readyClient() else { return }
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let fresh = try await client.agentPosts()
            guard mine == generation else { return }
            posts = fresh
            loadError = nil
            lastRefreshed = Date()
            let live = Set((fresh.reports + fresh.problems).map(\.id))
            save(opened.intersection(live), Self.openedKey) { opened = $0 }
            save(sentToTech.intersection(live), Self.sentKey) { sentToTech = $0 }
        } catch {
            guard mine == generation else { return }
            loadError = (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
        }
    }

    func refreshIfStale(app: AppModel, seconds: TimeInterval = 120) async {
        if let last = lastRefreshed, Date().timeIntervalSince(last) < seconds { return }
        await refresh(app: app)
    }

    /// The full Markdown, read once.
    func text(of post: AgentPost, app: AppModel) async throws -> String {
        markOpened(post)
        if let known = texts[post.id] { return known }
        if app.digest.isSample { return AgentPosts.sampleText }
        guard let client = await app.digest.readyClient() else { throw BoardError.sessionExpired }
        let text = try await client.agentPostText(post.id)
        texts[post.id] = text
        return text
    }

    func markOpened(_ post: AgentPost) { save(opened.union([post.id]), Self.openedKey) { opened = $0 } }

    func markAllOpened() { save(opened.union(reports.map(\.id)), Self.openedKey) { opened = $0 } }

    func markSentToTech(_ post: AgentPost) { save(sentToTech.union([post.id]), Self.sentKey) { sentToTech = $0 } }

    /// Takes it off the list; nil when it worked.
    func close(_ post: AgentPost, app: AppModel) async -> String? {
        if !app.digest.isSample {
            guard let client = await app.digest.readyClient() else { return "Sign in to the Ops board first." }
            do { try await client.closeAgentPost(post.id) } catch {
                return (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
            }
        }
        posts = AgentPosts(reports: reports.filter { $0.id != post.id }, problems: problems.filter { $0.id != post.id }, tech: posts?.tech)
        return nil
    }

    private func save(_ value: Set<String>, _ key: String, _ set: (Set<String>) -> Void) {
        set(value)
        UserDefaults.standard.set(value.sorted(), forKey: key)
    }
}
