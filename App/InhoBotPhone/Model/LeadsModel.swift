import Foundation
import InhoBotCore
import Observation

/// Open leads for the top of Home and the Home badge.
@MainActor
@Observable
final class LeadsModel {
    private(set) var open: [BoardLead] = []
    private(set) var loadError: String?
    private(set) var lastRefreshed: Date?
    @ObservationIgnored private var generation = 0

    func reset() {
        generation += 1
        open = []
        loadError = nil
        lastRefreshed = nil
    }

    func refresh(app: AppModel) async {
        generation += 1
        let mine = generation
        if app.digest.isSample {
            if lastRefreshed == nil { open = BoardLead.sample }
            lastRefreshed = Date()
            return
        }
        guard let client = await app.digest.readyClient() else { return }
        do {
            let fresh = try await client.leads()
            guard mine == generation else { return }
            open = fresh
            loadError = nil
            lastRefreshed = Date()
        } catch {
            guard mine == generation else { return }
            loadError = (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
        }
    }

    func refreshIfStale(app: AppModel, seconds: TimeInterval = 20) async {
        if let last = lastRefreshed, Date().timeIntervalSince(last) < seconds { return }
        await refresh(app: app)
    }

    /// Takes it off Home; nil when the Mac saved it.
    func done(_ lead: BoardLead, app: AppModel) async -> String? {
        if !app.digest.isSample {
            guard let client = await app.digest.readyClient() else { return "Sign in to the Ops board first." }
            do { try await client.leadDone(lead.id) } catch {
                return (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
            }
        }
        generation += 1         // a read already under way must not bring it back
        open.removeAll { $0.id == lead.id }
        return nil
    }
}
