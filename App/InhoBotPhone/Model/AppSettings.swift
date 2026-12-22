import Foundation

/// Non-secret preferences (UserDefaults). Secrets never go here: tokens and
/// the device key live only in the Keychain.
struct AppSettings: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case mock
        case live

        var id: String { rawValue }
        var title: String {
            switch self {
            case .mock: return "Mock Gateway"
            case .live: return "Live Gateway"
            }
        }
    }

    /// How long the app may stay in the background before Face ID is asked
    /// again. A fresh launch always asks. Changing it needs no reconnect, so it
    /// lives outside `AppSettings` (read live from UserDefaults).
    enum LockAfter: Int, CaseIterable, Identifiable {
        case immediately = 0
        case fifteenMinutes = 15
        case oneHour = 60
        case twoHours = 120

        static let storageKey = "settings.lockAfterMinutes"
        static let defaultValue = LockAfter.oneHour

        var id: Int { rawValue }
        var title: String {
            switch self {
            case .immediately: return "Every time"
            case .fifteenMinutes: return "After 15 minutes away"
            case .oneHour: return "After 1 hour away"
            case .twoHours: return "After 2 hours away"
            }
        }

        static var current: LockAfter {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: storageKey) != nil else { return defaultValue }
            return LockAfter(rawValue: defaults.integer(forKey: storageKey)) ?? defaultValue
        }

        var interval: TimeInterval { TimeInterval(rawValue * 60) }
    }

    var mode: Mode
    /// Tailscale Serve URL, e.g. `wss://<mac-name>.<tailnet>.ts.net`. Empty until Phase 0.
    var gatewayURL: String
    /// Stable per-install id sent as `client.instanceId` (not a secret).
    var instanceId: String

    private static let modeKey = "settings.mode"
    private static let urlKey = "settings.gatewayURL"
    private static let instanceKey = "settings.instanceId"

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        let instanceId: String
        if let stored = defaults.string(forKey: instanceKey) {
            instanceId = stored
        } else {
            instanceId = UUID().uuidString.lowercased()
            defaults.set(instanceId, forKey: instanceKey)
        }
        return AppSettings(
            mode: Mode(rawValue: defaults.string(forKey: modeKey) ?? "") ?? .mock,
            gatewayURL: defaults.string(forKey: urlKey) ?? "",
            instanceId: instanceId
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        defaults.set(gatewayURL, forKey: Self.urlKey)
        defaults.set(instanceId, forKey: Self.instanceKey)
    }
}
