import Foundation
import InhoBotCore
import Observation

/// Their pinned and hidden chats and the list's filter. Kept on the phone.
@MainActor
@Observable
final class ChatListModel {
    private(set) var prefs: ChatListPrefs
    /// Back to All chats on each launch, so a filter never hides new messages for days.
    var filter: ChatListFilter = .all

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "chatListPrefs.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        prefs = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ChatListPrefs.self, from: $0) } ?? ChatListPrefs()
    }

    func togglePin(_ id: String) {
        prefs.setPinned(id, !prefs.isPinned(id))
        save()
    }

    func toggleHidden(_ id: String) {
        prefs.setHidden(id, !prefs.isHidden(id))
        if prefs.hidden.isEmpty && filter == .hidden { filter = .all }
        save()
    }

    private func save() { defaults.set(try? JSONEncoder().encode(prefs), forKey: Self.key) }
}
