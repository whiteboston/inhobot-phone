import Foundation
import InhoBotCore
import Observation

/// The Digest tab: what got done each day, from the Ops board's
/// `/api/digests` (live) or sample data (mock mode).
@MainActor
@Observable
final class DigestModel {
    enum SignIn: Equatable {
        case unknown
        case signedOut
        case signedIn(until: Date)
        /// Mock mode: sample data, no board.
        case sample
    }

    private(set) var signIn: SignIn = .unknown
    private(set) var days: [String: BoardDigest] = [:]
    private(set) var todayDate: String = DayDigestPresentation.dayString(Date())
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var lastRefreshed: Date?
    /// "date|check id" of missed checks already sent to Tech (kept 8 days).
    private(set) var sentToTech: Set<String>
    /// Board address shown in Settings.
    private(set) var boardAddress: String?

    @ObservationIgnored private var client: BoardClient?
    @ObservationIgnored private var configuredKey: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let defaults: UserDefaults
    /// Simulator test of the sign-in flow in mock mode (see `configure`).
    @ObservationIgnored private var mockSignInTest = false
    /// Past days read from the board since this board was set up; saved copies still get one fresh read.
    @ObservationIgnored private var fetchedDays: Set<String> = []
    private static let sentKey = "digest.sentToTech"
    /// Where the board's last answers are kept on this iPhone (see `BoardCache`).
    static let cacheRoot = URL.applicationSupportDirectory.appending(path: "BoardCache", directoryHint: .isDirectory)

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sentToTech = Set(defaults.stringArray(forKey: Self.sentKey) ?? [])
    }

    var today: BoardDigest? { days[todayDate] }

    /// The signed-in board, for the Inbox tab (nil in mock mode or when signed out).
    var boardClient: BoardClient? { client }
    var isSample: Bool { signIn == .sample }

    /// Live: the board next to the Gateway. Mock: sample data. Keeps what is
    /// loaded when nothing changed (every return from the background calls it).
    func configure(gatewayURL: String?, keychain: KeychainCredentialStore?, mock: Bool) {
        let base = gatewayURL.flatMap(BoardClient.baseURL(forGateway:))
        let key = mock ? "mock" : (base?.absoluteString ?? "none")
        guard key != configuredKey else { return }
        configuredKey = key
        generation += 1
        days = [:]
        fetchedDays = []
        loadError = nil
        lastRefreshed = nil
        isLoading = false
        mockSignInTest = false
        boardAddress = mock ? nil : base?.absoluteString
        if mock {
            client = nil
            signIn = .sample
            #if DEBUG && targetEnvironment(simulator)
            // `xcrun simctl launch <device> app.inhobot.phone -SimulatorSkipsLock -MockBoardSignedOut`:
            // mock mode starts signed out and takes any token. Simulator debug builds only.
            if ProcessInfo.processInfo.arguments.contains("-MockBoardSignedOut") {
                mockSignInTest = true
                signIn = .signedOut
                boardAddress = "https://mock-board.invalid:8443"
            }
            #endif
        } else if let base, let keychain {
            client = BoardClient(baseURL: base, store: KeychainBoardSessionStore(keychain: keychain), cacheRoot: Self.cacheRoot)
            signIn = .unknown
            loadCached()
        } else {
            client = nil
            signIn = .signedOut
            loadError = "Set the Gateway address in Settings first; the board is on the same Mac."
        }
    }

    func refreshSignIn() async {
        guard let client else { return }
        switch await client.sessionState() {
        case .signedIn(let session):
            signIn = .signedIn(until: session.expiresAt)
        case .signedOut:
            signIn = .signedOut
        case .unreadable:
            // The Keychain was locked just now (this used to sign them out of the board again and
            // again). Keep the sign-in as it was; the next refresh reads it again.
            break
        }
    }

    /// The board client once the owner is signed in, checking the saved sign-in again first when the app thinks the owner isn't,
    /// so a sign-out that came from a locked moment clears by itself on the next refresh.
    func readyClient() async -> BoardClient? {
        if signIn == .unknown || signIn == .signedOut { await refreshSignIn() }
        if case .signedIn = signIn { return client }
        return nil
    }

    /// Returns an error message, or nil once signed in.
    func signIn(token: String) async -> String? {
        if mockSignInTest {
            guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "That token didn't match the board's." }
            signIn = .sample
            await loadWeek(force: true)
            return nil
        }
        guard let client else { return "The board address isn't set." }
        do {
            let session = try await client.signIn(token: token)
            signIn = .signedIn(until: session.expiresAt)
            loadError = nil
            await loadWeek(force: true)
            return nil
        } catch let error as BoardError {
            return Self.describe(error)
        } catch {
            return error.localizedDescription
        }
    }

    func signOut() async {
        try? await client?.signOut()
        days = [:]
        if client != nil || mockSignInTest { signIn = .signedOut }
    }

    /// The last checklist this iPhone saw, so Home and Digest aren't empty while the board answers. A saved "today"
    /// counts only while it is still that day.
    private func loadCached() {
        guard let client, let saved = client.cachedDigest() else { return }
        let date = saved.digest.today ?? saved.digest.date
        guard date == DayDigestPresentation.dayString(Date()) else { return }
        todayDate = date
        days[saved.digest.date] = saved.digest
        lastRefreshed = saved.savedAt
        for day in weekDates where day != todayDate {
            if let past = client.cachedDigest(date: day) { days[day] = past.digest }
        }
    }

    /// Today (always fresh) and the earlier days of this week (once).
    func loadWeek(force: Bool = false) async {
        if isLoading && !force { return }   // the read already under way answers this one
        if signIn == .unknown || signIn == .signedOut { await refreshSignIn() }
        switch signIn {
        case .signedIn, .sample: break
        default: return
        }
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let today = try await fetch(nil)
            guard mine == generation else { return }
            todayDate = today.today ?? today.date
            days[today.date] = today
            lastRefreshed = Date()
            loadError = nil
            for date in weekDates where date != todayDate && (force || !fetchedDays.contains(date)) {
                let day = try await fetch(date)
                guard mine == generation else { return }
                days[date] = day
                fetchedDays.insert(date)
            }
            pruneSent()
        } catch let error as BoardError {
            guard mine == generation else { return }
            if error == .sessionExpired || error == .notSignedIn { signIn = .signedOut }
            loadError = Self.describe(error)
        } catch {
            guard mine == generation else { return }
            loadError = error.localizedDescription
        }
    }

    /// Monday through today, newest first.
    var weekDates: [String] {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        let today = Self.date(from: todayDate, calendar: calendar) ?? Date()
        return DayDigestPresentation.weekDates(today: today, calendar: calendar)
    }

    func isSent(_ item: ChecklistItem, date: String) -> Bool { isSent(id: item.id, date: date) }
    /// Any other line on the Digest: "post:touches/08:00", "blog:site-c", "row:qa/Blocked".
    func isSent(id: String, date: String) -> Bool { sentToTech.contains("\(date)|\(id)") }

    /// Missed checks on `date` not yet sent to Tech.
    func unsentMisses(on date: String) -> [ChecklistItem] {
        guard let day = days[date] else { return [] }
        return DayDigestPresentation.totalsMissed(day).filter { !isSent($0, date: date) }
    }

    /// This week's missed checks not yet sent to Tech.
    var unsentWeekMisses: Int { weekDates.reduce(0) { $0 + unsentMisses(on: $1).count } }

    func markSent(_ item: ChecklistItem, date: String) { markSent(id: item.id, date: date) }

    func markSent(id: String, date: String) {
        sentToTech.insert("\(date)|\(id)")
        defaults.set(sentToTech.sorted(), forKey: Self.sentKey)
    }

    private func fetch(_ date: String?) async throws -> BoardDigest {
        if signIn == .sample {
            return MockBoardData.digest(date: date, today: DayDigestPresentation.dayString(Date()))
        }
        guard let client else { throw BoardError.notSignedIn }
        return try await client.digests(date: date)
    }

    private func pruneSent() {
        let keep = Set(weekDates).union([todayDate])
        let cutoff = Calendar.current.date(byAdding: .day, value: -8, to: Date()).map { DayDigestPresentation.dayString($0) } ?? ""
        let before = sentToTech.count
        sentToTech = sentToTech.filter { key in
            let date = String(key.prefix(10))
            return keep.contains(date) || date >= cutoff
        }
        if sentToTech.count != before { defaults.set(sentToTech.sorted(), forKey: Self.sentKey) }
    }

    static func date(from day: String, calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    static func describe(_ error: BoardError) -> String {
        switch error {
        case .notSignedIn: return "Sign in to the Ops board to see the digest."
        case .signInRejected: return "That token didn't match the board's."
        case .sessionExpired: return "The board sign-in ended. Sign in again."
        case .signInUnreadable: return "Couldn't open your saved board sign-in just now. Pull down to try again."
        case .unexpectedStatus(let code): return "The board answered \(code)."
        case .refused(let message): return message
        case .badResponse(let message): return message
        case .network(let message): return "Couldn't reach the board: \(message)"
        }
    }
}
