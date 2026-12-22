import InhoBotCore
import SwiftUI

/// What got done: green checks when all is good, misses in red with a swipe
/// to send them to Tech; and, as a third segment, what's broken (owner
/// 2026-12-18: Errors merged into the Digest, its swipes kept). Anything that
/// needs Jamie lives on the Feed.
enum DigestPeriod: String, CaseIterable, Identifiable {
    case today = "Today"
    case week = "This week"
    case errors = "Errors"
    var id: String { rawValue }
}

struct DigestView: View {
    @Environment(AppModel.self) private var app
    @State private var showSignIn = false
    @State private var sendFailure: String?

    private var model: DigestModel { app.digest }

    var body: some View {
        @Bindable var router = app.router
        List {
            Section {
                Picker("Period", selection: $router.digestPeriod) {
                    ForEach(DigestPeriod.allCases) { period in
                        Text(label(period)).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            switch router.digestPeriod {
            case .errors:
                ErrorsSections(sendFailure: $sendFailure, showSignIn: $showSignIn)
            case .today, .week:
                if model.signIn == .signedOut {
                    Section {
                        ContentUnavailableView {
                            Label("Sign in to the Ops board", systemImage: "person.badge.key")
                        } description: {
                            Text(model.loadError ?? "The digest comes from the board on your Mac, over Tailscale.")
                        } actions: {
                            Button("Sign in") { showSignIn = true }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .listRowBackground(Color.clear)
                } else {
                    if let error = model.loadError {
                        Section { Text(error).font(.footnote).foregroundStyle(.red) }
                    }
                    if router.digestPeriod == .today {
                        if let today = model.today {
                            DayDigestSections(digest: today)
                        } else if model.isLoading {
                            Section { ProgressView("Loading today…").frame(maxWidth: .infinity) }
                        }
                    } else {
                        WeekSection()
                    }
                }
            }
        }
        .navigationTitle("Digest")
        .modifier(UpdatedSubtitle(date: router.digestPeriod == .errors ? app.ops.lastRefreshed : model.lastRefreshed))
        .refreshable {
            if router.digestPeriod == .errors {
                await ErrorsSections.refresh(app: app)
            } else {
                await model.loadWeek(force: true)
            }
        }
        .navigationDestination(for: InboxRoute.self) { route in
            InboxDetailView(entryId: route.id)
        }
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .alert("Couldn't send to Tech", isPresented: Binding(get: { sendFailure != nil }, set: { if !$0 { sendFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sendFailure ?? "")
        }
        .task {
            if let last = model.lastRefreshed, Date().timeIntervalSince(last) < 120 { return }
            await model.loadWeek()
        }
        .task(id: router.digestPeriod) {
            if router.digestPeriod == .errors { await ErrorsSections.refreshIfStale(app: app) }
        }
    }

    private func label(_ period: DigestPeriod) -> String {
        guard period == .errors else { return period.rawValue }
        let n = app.errorsBadgeCount
        return n > 0 ? "Errors (\(n))" : "Errors"
    }
}

/// The summary and one bubble (section) per agent for one day.
struct DayDigestSections: View {
    let digest: BoardDigest

    var body: some View {
        let totals = DayDigestPresentation.totals(digest)
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(totals.done) of \(totals.due) done")
                        .font(.title2.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
                    if totals.missed == 0 {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).font(.title2)
                    } else {
                        Text("\(totals.missed) missed")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                }
                Text(subtitle(totals))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        if let posts = digest.posts, !posts.isEmpty {
            DayWorkSection(title: "Posts", doneWord: "posted", items: posts, date: digest.date)
        }
        if let blogs = digest.blogs, !blogs.isEmpty {
            DayWorkSection(title: "Blogs", doneWord: "merged", items: blogs, date: digest.date)
        }
        ForEach(DayDigestPresentation.agents(digest)) { bubble in
            AgentBubble(bubble: bubble, date: digest.date)
        }
        if let errors = digest.errors, !errors.isEmpty {
            Section {
                Text("Some digest rows couldn't be read: \(errors.joined(separator: ", "))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func subtitle(_ totals: DayTotals) -> String {
        var parts: [String] = []
        if let checked = digest.checkedAt { parts.append("Checked at \(checked) CT") }
        if totals.pending > 0 { parts.append("\(totals.pending) more due later") }
        return parts.isEmpty ? "Daily checklist" : parts.joined(separator: " · ")
    }
}

/// Today's posts or blog articles, folded like the agents' checks: anything late shows; the rest open
/// under one arrow row.
struct DayWorkSection: View {
    @Environment(AppModel.self) private var app
    let title: String
    let doneWord: String
    let items: [DayWorkItem]
    let date: String
    @State private var expanded = false

    private var missed: [DayWorkItem] { items.filter { $0.state == .missed } }
    private var rest: [DayWorkItem] { items.filter { $0.state != .missed } }

    var body: some View {
        Section {
            ForEach(missed) { item in
                row(item)
            }
            if !rest.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    ForEach(rest) { item in
                        row(item)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: title == "Blogs" ? "doc.text" : "photo.on.rectangle").foregroundStyle(.green)
                        Text(summary).font(.subheadline)
                    }
                }
            }
        } header: {
            HStack {
                Text(title)
                Spacer()
                if missed.isEmpty {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel("Nothing late")
                } else {
                    Text("\(missed.count) late").foregroundStyle(.red)
                }
            }
            .font(.subheadline.weight(.semibold))
            .textCase(nil)
        }
    }

    /// "1 posted, 13 due later".
    private var summary: String {
        let done = rest.filter { $0.state == .checked }.count
        let later = rest.count - done
        return later == 0 ? "\(done) \(doneWord)" : "\(done) \(doneWord), \(later) due later"
    }

    private func row(_ item: DayWorkItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon(item.state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).font(.subheadline.weight(item.state == .missed ? .semibold : .regular))
                    if let time = item.timeLabel {
                        Text(time).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Text(item.detail)
                    .font(.footnote)
                    .foregroundStyle(item.state == .missed ? Color.red : Color.secondary)
                if item.waitsForHer {
                    Button {
                        app.router.tab = .feed
                    } label: {
                        Label("Approve it on the Feed", systemImage: "tray.full").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                } else if item.state == .missed {
                    SendToTechButton(sent: app.digest.isSent(id: item.id, date: date), tech: app.techNote(item.id, date: date)) {
                        await app.sendToTech(problem: "\(item.name) \(title == "Blogs" ? "blog" : "post")" + (item.timeLabel.map { " at " + $0 } ?? "")
                                                + " is late", detail: item.detail, id: item.id, date: date)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func icon(_ state: ChecklistItem.State) -> some View {
        switch state {
        case .checked: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .missed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .pending, .unconfirmed: Image(systemName: "clock").foregroundStyle(.secondary)
        }
    }
}

struct AgentBubble: View {
    @Environment(AppModel.self) private var app
    let bubble: AgentDayDigest
    let date: String
    @State private var showChecks = false
    @State private var sending: Set<String> = []
    @State private var sendFailure: String?

    var body: some View {
        Section {
            ForEach(bubble.missed) { item in
                missedRow(item)
            }
            ForEach(bubble.doneRows, id: \.self) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: row.warn ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(row.warn ? .orange : .green)
                        Text(row.label).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text(row.value)
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline)
                    if row.warn && !DayDigestPresentation.notForTech.contains(row.label) {
                        let id = "row:\(bubble.agentId)/\(row.label)"
                        SendToTechButton(sent: app.digest.isSent(id: id, date: date), tech: app.techNote(id, date: date)) {
                            await app.sendToTech(problem: "\(AgentCatalog.displayName(for: bubble.agentId)): \(row.label)", detail: row.value, id: id, date: date)
                        }
                        .padding(.leading, 28)
                    }
                }
            }
            if bubble.agentId == "pitch-planner", let report {
                NavigationLink(value: MoreRoute.report(report)) {
                    Label("Full report", systemImage: "doc.text").font(.subheadline)
                }
            }
            if !bubble.checked.isEmpty || !bubble.pending.isEmpty {
                DisclosureGroup(isExpanded: $showChecks) {
                    ForEach(bubble.checked) { item in
                        checkRow(item, symbol: "checkmark", color: .green)
                    }
                    ForEach(bubble.pending) { item in
                        checkRow(item, symbol: "clock", color: .secondary)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "checklist.checked").foregroundStyle(.green)
                        Text(checksLabel).font(.subheadline)
                    }
                }
            }
        } header: {
            HStack(spacing: 8) {
                if AgentCatalog.products.contains(bubble.agentId) {
                    Image(systemName: bubble.agentId == "touches" ? "soccerball" : "sportscourt.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(BrandColors.color(bubble.agentId), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .accessibilityHidden(true)
                } else {
                    AgentAvatar(agentId: bubble.agentId,
                                symbolName: AgentCatalog.entry(for: bubble.agentId)?.symbolName ?? "circle.hexagongrid", size: 26, tinted: false)
                }
                Text(AgentCatalog.displayName(for: bubble.agentId))
                Spacer()
                if bubble.allGood {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        .accessibilityLabel("All done")
                } else if bubble.missed.isEmpty {
                    Text("Needs a look").foregroundStyle(.orange)
                } else {
                    Text("\(bubble.missed.count) missed").foregroundStyle(.red)
                }
            }
            .font(.subheadline.weight(.semibold))
            .textCase(nil)
        }
        .alert("Couldn't send to Tech", isPresented: Binding(get: { sendFailure != nil }, set: { if !$0 { sendFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sendFailure ?? "")
        }
    }

    /// The Pitch Planner report behind the numbers (it covers Touches and the NBTX downloads too).
    private var report: AgentPost? {
        app.reports.reports.first { post in
            post.agent == "analyst" && post.title.hasPrefix("Pitch Planner daily")
                && post.date.map { DayDigestPresentation.dayString($0) == date } == true
        }
    }

    private var checksLabel: String {
        var text = "\(bubble.checked.count) check\(bubble.checked.count == 1 ? "" : "s") done"
        if !bubble.pending.isEmpty { text += ", \(bubble.pending.count) due later" }
        return text
    }

    private func checkRow(_ item: ChecklistItem, symbol: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color).font(.caption)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.what).font(.footnote)
                if !item.detail.isEmpty {
                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func missedRow(_ item: ChecklistItem) -> some View {
        let sent = app.digest.isSent(item, date: date)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.what).font(.subheadline.weight(.semibold))
                if !item.detail.isEmpty {
                    Text(item.detail).font(.footnote).foregroundStyle(.secondary)
                }
                SendToTechButton(sent: sent, tech: app.techNote("check:" + item.id, date: date)) { await app.sendToTech(item, date: date) }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                Task { await send(item) }
            } label: {
                Label(sent ? "Send again" : "Send to Tech", systemImage: "wrench.and.screwdriver")
            }
            .tint(.blue)
        }
    }

    private func send(_ item: ChecklistItem) async {
        guard !sending.contains(item.id) else { return }
        sending.insert(item.id)
        defer { sending.remove(item.id) }
        if let failure = await app.sendToTech(item, date: date) {
            sendFailure = failure
        }
    }
}

/// One line per day this week; tap a day to open it. Misses go to Tech by swiping a day, or all at once.
struct WeekSection: View {
    @Environment(AppModel.self) private var app
    @State private var sending: Set<String> = []
    @State private var sendFailure: String?

    var body: some View {
        let model = app.digest
        Section {
            ForEach(model.weekDates, id: \.self) { date in
                if let day = model.days[date] {
                    NavigationLink {
                        List { DayDigestSections(digest: day) }
                            .navigationTitle(Self.title(date, today: model.todayDate))
                    } label: {
                        dayRow(date, day: day, today: model.todayDate)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if DayDigestPresentation.totals(day).missed > 0 {
                            let fresh = !model.unsentMisses(on: date).isEmpty
                            Button {
                                Task { await send([date], key: date, again: !fresh) }
                            } label: {
                                Label(fresh ? "Send to Tech" : "Send again", systemImage: "wrench.and.screwdriver")
                            }
                            .tint(.blue)
                        }
                    }
                } else {
                    HStack {
                        Text(Self.title(date, today: model.todayDate))
                        Spacer()
                        if model.isLoading { ProgressView().controlSize(.small) }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
        if let sendFailure {
            Section {
                Label("Couldn't send to Tech: \(sendFailure)", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func send(_ dates: [String], key: String, again: Bool = false) async {
        guard sending.isEmpty else { return }
        sending.insert(key)
        defer { sending.remove(key) }
        sendFailure = await app.sendMissesToTech(dates: dates, again: again)
    }

    private func dayRow(_ date: String, day: BoardDigest, today: String) -> some View {
        let totals = DayDigestPresentation.totals(day)
        let allSent = totals.missed > 0 && app.digest.unsentMisses(on: date).isEmpty
        return HStack(spacing: 10) {
            Image(systemName: totals.missed == 0 ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(totals.missed == 0 ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(date, today: today))
                if sending.contains(date) {
                    Text("Sending to Tech…").font(.caption).foregroundStyle(.secondary)
                } else if allSent {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("Sent to Tech")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                }
            }
            Spacer()
            Text(totals.missed == 0 ? "\(totals.done) of \(totals.due) done" : "\(totals.missed) missed")
                .font(.subheadline)
                .foregroundStyle(totals.missed == 0 ? Color.secondary : Color.red)
                .monospacedDigit()
        }
    }

    static func title(_ date: String, today: String) -> String {
        if date == today { return "Today" }
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        guard let day = DigestModel.date(from: date, calendar: calendar) else { return date }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter.string(from: day)
    }
}

/// One-time board sign-in with the board access token. The token is sent
/// once and not kept; the 30-day session goes to the Keychain.
struct BoardSignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Board access token", text: $token)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("The same token as the board's sign-in page. It's used once and not kept; the sign-in lasts 30 days, and what you approve counts as you.")
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(.red).font(.footnote) }
                }
                if let address = app.digest.boardAddress {
                    Section("Board") { Text(address).font(.footnote).textSelection(.enabled) }
                }
            }
            .navigationTitle("Ops board sign-in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Sign in") { Task { await submit() } }
                            .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func submit() async {
        working = true
        defer { working = false }
        failure = await app.digest.signIn(token: token)
        if failure == nil {
            token = ""
            dismiss()
        }
    }
}
