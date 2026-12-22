import InhoBotCore
import SwiftUI
import UIKit
import UserNotifications

/// Push alerts from the Mac: a finished agent reply in the app's chats, and new emails and DMs waiting for their reply.
/// This iPhone's APNs token goes to the Ops board, which sends the alerts through Apple.
@MainActor
@Observable
final class PushModel {
    enum Registration: Equatable {
        case idle
        /// Mock mode, or no board sign-in: the Mac can't be told where to send.
        case needsBoard
        case working
        case registered(sending: Bool, why: String?)
        case failed(String)
    }

    private(set) var token: String?
    private(set) var tokenError: String?
    private(set) var registration: Registration = .idle
    var alertChats: Bool { didSet { defaults.set(alertChats, forKey: Self.chatsKey) } }
    var alertEmails: Bool { didSet { defaults.set(alertEmails, forKey: Self.emailsKey) } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var lastSent: String?
    private static let chatsKey = "push.alertChats"
    private static let emailsKey = "push.alertEmails"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        alertChats = defaults.object(forKey: Self.chatsKey) as? Bool ?? true
        alertEmails = defaults.object(forKey: Self.emailsKey) as? Bool ?? true
    }

    /// "lead" is always on: the switches never keep a lead from buzzing this phone.
    var kinds: [String] { (alertChats ? ["chat"] : []) + (alertEmails ? ["email"] : []) + ["lead"] }

    /// Xcode-installed (Debug) builds get tokens from Apple's sandbox; an App Store or TestFlight build would not.
    static var environment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    /// Asks iOS for this iPhone's push token. Apple recommends doing it every launch; it's cheap.
    func requestToken() {
        UIApplication.shared.registerForRemoteNotifications()
    }

    func didReceive(token data: Data) {
        token = data.map { String(format: "%02x", $0) }.joined()
        tokenError = nil
    }

    func didFail(_ error: Error) {
        tokenError = error.localizedDescription
    }

    /// Tells the Mac this iPhone's token and which alerts it wants. Skips when nothing changed since the last
    /// confirmed registration.
    func register(with client: BoardClient?) async {
        guard let token else { return }
        guard let client else {
            registration = .needsBoard
            return
        }
        let key = "\(token)|\(kinds.joined(separator: ","))"
        if key == lastSent, case .registered = registration { return }
        registration = .working
        do {
            let status = try await client.registerPush(token: token, environment: Self.environment, kinds: kinds,
                                                       device: UIDevice.current.name)
            lastSent = key
            registration = .registered(sending: status.sending, why: status.why)
        } catch let error as BoardError {
            registration = .failed(DigestModel.describe(error))
        } catch {
            registration = .failed(error.localizedDescription)
        }
    }

    /// One test alert from the Mac to this iPhone. Returns what to show them.
    func sendTest(with client: BoardClient?) async -> String {
        guard let token, let client else { return "Sign in to the board first." }
        do {
            return try await client.testPush(token: token)
        } catch let error as BoardError {
            return DigestModel.describe(error)
        } catch {
            return error.localizedDescription
        }
    }
}

/// Receives the push token from iOS and handles alerts: a tap opens the chat or the Inbox, and an alert for the
/// chat already on screen is not shown.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor weak var app: AppModel? {
        didSet {
            guard let app else { return }
            if let token = pendingToken {
                pendingToken = nil
                app.pushTokenArrived(token)
            }
            if let route = pendingRoute {
                pendingRoute = nil
                app.openPushRoute(route)
            }
        }
    }
    @MainActor private var pendingToken: Data?
    @MainActor private var pendingRoute: [String: String]?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    @MainActor
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        if let app { app.pushTokenArrived(deviceToken) } else { pendingToken = deviceToken }
    }

    @MainActor
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        app?.push.didFail(error)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let route = Self.route(notification.request.content.userInfo)
        Task { @MainActor in
            let show = self.app?.shouldShowPush(route) ?? true
            completionHandler(show ? [.banner, .list, .sound] : [])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let route = Self.route(response.notification.request.content.userInfo)
        Task { @MainActor in
            if let app = self.app { app.openPushRoute(route) } else { self.pendingRoute = route }
            completionHandler()
        }
    }

    static func route(_ info: [AnyHashable: Any]) -> [String: String] {
        ((info["route"] as? [String: Any]) ?? [:]).compactMapValues { $0 as? String }
    }
}
