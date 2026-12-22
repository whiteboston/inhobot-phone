import AVKit
import InhoBotCore
import SwiftUI

/// The clean action feed: what waits on Jamie, each ready to act on. The same items as the board's "Needs you" page
/// plus agent questions, the sales batch, leads who wrote back and inbox replies.
struct FeedView: View {
    @Environment(AppModel.self) private var app
    @State private var showSignIn = false
    @State private var openCard: BoardCard?
    /// Their filter choice, remembered between opens.
    @AppStorage("feedFilter") private var savedFilter = FeedFilter.all

    private var feed: FeedModel { app.feed }

    private var questions: [(question: AgentQuestion, agent: AgentListItem)] {
        // Support isn't a chat, but a question it asks still waits here.
        return (app.chatItems + [app.supportItem].compactMap { $0 }).flatMap { item in
            app.questions.pending(for: item.sessionKey).map { (question: $0, agent: item) }
        }
    }

    private var isEmpty: Bool {
        questions.isEmpty && feed.agentAsks.isEmpty && feed.askResults.isEmpty && feed.asks.isEmpty && feed.reviews.isEmpty && feed.pendingSales.isEmpty
            && app.inbox.waiting.isEmpty
    }

    /// One group per item on the Feed (who handles it), for the filter row and its counts.
    private var itemGroups: [String] {
        questions.map { FeedFilter.group(forAgent: $0.agent.agentId) }
            + feed.agentAsks.map(\.group)
            + feed.askResults.map(\.group)
            + Array(repeating: FeedFilter.contentGroup, count: feed.asks.count + feed.reviews.count)
            + Array(repeating: FeedFilter.salesGroup,
                    count: feed.pendingSales.count)
            + Array(repeating: FeedFilter.inboxGroup, count: app.inbox.waiting.count)
    }

    private var filter: String { FeedFilter.current(savedFilter, in: itemGroups) }
    private func shows(_ group: String) -> Bool { filter == FeedFilter.all || filter == group }

    var body: some View {
        let shownQuestions = questions.filter { shows(FeedFilter.group(forAgent: $0.agent.agentId)) }
        let shownAgentAsks = feed.agentAsks.filter { shows($0.group) }
        let shownResults = feed.askResults.filter { shows($0.group) }
        let shownAsks = shows(FeedFilter.contentGroup) ? feed.asks : []
        let shownReviews = shows(FeedFilter.contentGroup) ? feed.reviews : []
        List {
            if let choices = FeedFilter.choices(itemGroups) {
                Section {
                    FeedFilterBar(choices: choices, selected: filter) { savedFilter = $0 }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }
            if app.digest.signIn == .signedOut {
                Section {
                    Button("Sign in to the Ops board") { showSignIn = true }
                }
            }
            if let error = feed.loadError {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            if isEmpty && !feed.isLoading && app.digest.signIn != .signedOut {
                ContentUnavailableView("Nothing needs you", systemImage: "checkmark.circle",
                                       description: Text("Agents have everything in hand."))
                    .listRowBackground(Color.clear)
            }
            if !shownQuestions.isEmpty {
                Section {
                    ForEach(shownQuestions, id: \.question.id) { entry in
                        QuestionCard(question: entry.question, agentName: entry.agent.displayName)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    FeedHeader(title: "Agents are asking", count: shownQuestions.count, symbol: "questionmark.bubble")
                }
            }
            if !shownAgentAsks.isEmpty || !shownAsks.isEmpty {
                Section {
                    ForEach(shownAgentAsks) { ask in
                        AgentAskCard(ask: ask, post: feed.card(ask.post), onOpenPost: { openCard = $0 })
                            .modifier(SwipeToAsk(card: ask.reference))
                    }
                    ForEach(shownAsks) { ask in
                        OwnerAskCard(ask: ask)
                            .modifier(SwipeToAsk(card: ask.reference))
                    }
                } header: {
                    FeedHeader(title: "Waiting on you", count: shownAgentAsks.count + shownAsks.count, symbol: "hand.raised")
                }
            }
            // Today's posts first, then tomorrow's, so nothing due sits at the bottom.
            ForEach(BoardFeedRules.reviewDays(shownReviews, today: feed.today)) { day in
                Section {
                    ForEach(day.cards) { card in
                        ReviewCard(card: card, onOpen: { openCard = card })
                    }
                } header: {
                    FeedHeader(title: "Ready for review · \(day.title)", count: day.cards.count, symbol: "checkmark.rectangle.stack")
                }
            }
            // Decisions stay pinned at the top (questions, then what's waiting on them), posts next;
            // receipts for answers already done come after them.
            if !shownResults.isEmpty {
                Section {
                    ForEach(shownResults) { result in
                        AgentAskResultRow(result: result)
                    }
                } header: {
                    FeedHeader(title: "Your answers, done on the Mac", count: shownResults.count, symbol: "checkmark.seal")
                }
            }
            if shows(FeedFilter.contentGroup) && !feed.changes.isEmpty {
                Section {
                    NavigationLink {
                        ChangesView()
                    } label: {
                        ChangesLinkLabel(open: feed.openChangeCount)
                    }
                }
            }
            // Only emails still waiting on them. Leads who wrote back are the Sales agent's work; it asks with a card
            // when one needs them.
            if shows(FeedFilter.salesGroup) && !feed.pendingSales.isEmpty {
                SalesBatchSection()
            }
            if shows(FeedFilter.inboxGroup) && !app.inbox.waiting.isEmpty {
                Section {
                    ForEach(app.inbox.waiting.prefix(3)) { entry in
                        Button {
                            app.router.tab = .inbox
                        } label: {
                            InboxRow(entry: entry, action: nil)
                        }
                        .buttonStyle(.plain)
                    }
                    if app.inbox.waiting.count > 3 {
                        Button("See all \(app.inbox.waiting.count) in Inbox") { app.router.tab = .inbox }
                    }
                } header: {
                    FeedHeader(title: "Replies to send", count: app.inbox.waiting.count, symbol: "envelope")
                }
            }
        }
        .navigationTitle("Feed")
        .navigationDestination(item: $openCard) { card in
            ReviewDetailView(card: card)
        }
        .modifier(UpdatedSubtitle(date: feed.lastRefreshed))
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .refreshable { await refreshAll() }
        .task {
            if let last = feed.lastRefreshed, Date().timeIntervalSince(last) < 30 { return }
            await refreshAll()
        }
        .onChange(of: app.digest.signIn) { _, _ in
            Task { await refreshAll() }
        }
        .task(id: feed.hasRunningResult) {
            // The NBTX save to Resend takes up to a few minutes: check back while one is running and the Feed is open.
            while feed.hasRunningResult && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                if Task.isCancelled { break }
                await feed.refresh(app: app)
            }
        }
    }

    private func refreshAll() async {
        async let board: Void = feed.refresh(app: app)
        async let inbox: Void = app.inbox.refresh(app: app)
        if let service = app.service { await app.questions.refresh(using: service) }
        _ = await (board, inbox)
    }
}

/// All, then one choice per group with items, each with its count; one at a time.
struct FeedFilterBar: View {
    let choices: [(name: String, count: Int)]
    let selected: String
    let select: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(choices, id: \.name) { choice in
                    let on = choice.name == selected
                    Button {
                        select(choice.name)
                    } label: {
                        HStack(spacing: 5) {
                            Text(choice.name)
                            Text("\(choice.count)").monospacedDigit().opacity(0.75)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? Color.blue : Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityLabel("\(choice.name), \(choice.count)")
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

/// "Changes you asked for · 2 being made".
struct ChangesLinkLabel: View {
    let open: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checklist")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Color.indigo, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Changes you asked for").font(.body)
                Text(open > 0 ? "\(open) being made or waiting" : "All answered")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct FeedHeader: View {
    let title: String
    let count: Int
    let symbol: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            Text(title)
            Spacer()
            Text("\(count)")
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.18), in: Capsule())
        }
        .font(.subheadline.weight(.semibold))
        .textCase(nil)
    }
}

/// Brand dot + name and when, as on the board's cards.
struct BrandLine: View {
    let brand: String
    let when: String

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(BrandColors.color(brand)).frame(width: 8, height: 8)
            Text(BoardFeedRules.brandName(brand)).font(.caption.weight(.semibold))
            Spacer()
            if !when.isEmpty {
                Text(when).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

enum BrandColors {
    static func color(_ brand: String) -> Color {
        switch brand {
        case "whiteboston", "wb": return Color(red: 0.24, green: 0.35, blue: 0.95)
        case "pitch-planner", "pitch": return Color(red: 0.09, green: 0.64, blue: 0.29)
        case "touches": return Color(red: 0.92, green: 0.35, blue: 0.05)
        case "jl", "jlane": return Color(red: 0.86, green: 0.15, blue: 0.47)
        case "nbtx-guide", "nbtx": return Color(red: 0.03, green: 0.57, blue: 0.70)
        case "riverside-fc": return Color(red: 0.40, green: 0.64, blue: 0.05)
        case "sample-world": return Color(red: 0.85, green: 0.47, blue: 0.02)
        default: return .gray
        }
    }
}

// MARK: - Waiting on you

struct OwnerAskCard: View {
    @Environment(AppModel.self) private var app
    let ask: OwnerAsk
    @State private var busy: String?
    @State private var failure: String?
    @State private var confirmSpend = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BrandLine(brand: ask.brand, when: ask.when(today: app.feed.today))
            Text(ask.title).font(.body.weight(.semibold))
            if !ask.subtitle.isEmpty {
                Text(ask.subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            if ask.kind == "spend" {
                Button {
                    confirmSpend = true
                } label: {
                    Label(busy == "spend" ? "Sending…" : "Authorize \(credits) credits", systemImage: "dollarsign.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy != nil)
            } else if !ask.choices.isEmpty {
                ForEach(Array(ask.choices.enumerated()), id: \.element) { index, choice in
                    Button {
                        Task { await send(choice) }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text(["A", "B", "C", "D"][index])
                                .font(.caption.weight(.bold))
                                .frame(width: 22, height: 22)
                                .background(Color.accentColor.opacity(0.15), in: Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text(busy == choice.answer ? "Sending…" : choice.label).font(.subheadline.weight(.semibold))
                                if !choice.detail.isEmpty {
                                    Text(choice.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy != nil)
                }
            } else {
                Text("Answer this one on the board.").font(.caption).foregroundStyle(.secondary)
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .alert("Spend up to \(credits) credits?", isPresented: $confirmSpend) {
            Button("Yes, authorize") { Task { await authorize() } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text(ask.spendConfirm)
        }
    }

    private var credits: String { (ask.credits ?? 0).formatted(.number) }

    private func send(_ choice: OwnerAsk.Choice) async {
        busy = choice.answer
        failure = await app.feed.answer(ask, choice: choice, app: app)
        busy = nil
    }

    private func authorize() async {
        busy = "spend"
        failure = await app.feed.authorize(ask, app: app)
        busy = nil
    }
}

// MARK: - Agents' asks

/// One agent's approval or decision: its face, the question, the details (tap to read all) and its buttons. Buttons
/// that send, publish or spend ask "are you sure?" first, in a centered alert.
struct AgentAskCard: View {
    @Environment(AppModel.self) private var app
    let ask: AgentAsk
    /// The post or blog the ask is about, with its picture and a way to open it.
    var post: BoardCard? = nil
    var onOpenPost: ((BoardCard) -> Void)? = nil
    @State private var expanded = false
    @State private var busy: String?
    @State private var failure: String?
    @State private var confirming: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentAvatar(agentId: ask.agent, symbolName: "person.crop.circle", size: 26)
                Text(ask.agentName).font(.caption.weight(.semibold))
                Spacer()
                if let at = ask.updatedAt ?? ask.createdAt {
                    Text(at, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(ask.title).font(.body.weight(.semibold))
            if let post, let onOpenPost {
                postLine(post) { onOpenPost(post) }
            }
            if !ask.body.isEmpty {
                Text(Self.markdown(ask.body))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(expanded ? nil : 3)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }
                    .accessibilityHint(expanded ? "Shows less" : "Shows all of it")
            }
            if let expires = ask.expiresAt {
                Text("Open until \(expires.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary)
            }
            options
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .alert("\(confirming ?? "")?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { option in
            Button(option) { Task { await send(option) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(ask.confirmText.isEmpty ? "\(ask.agentName) goes ahead as soon as you confirm." : ask.confirmText)
        }
    }

    /// Which post it is, its picture (tap to open) and See the post.
    private func postLine(_ card: BoardCard, open: @escaping () -> Void) -> some View {
        let isBlog = card.kind == "blogs"
        let brand = isBlog ? card.site : (card.raw["post_now_brand"]?.stringValue ?? card.brand)
        return HStack(alignment: .top, spacing: 12) {
            if !isBlog && !card.previews.isEmpty {
                SwipeImages(paths: card.previews, videoCount: card.videoCount, size: CGSize(width: 96, height: 120), onOpen: open)
                    .accessibilityLabel("Open the post")
            }
            VStack(alignment: .leading, spacing: 6) {
                BrandLine(brand: brand, when: BoardFeedRules.when(card, today: app.feed.today))
                Text(BoardFeedRules.title(card).title).font(.subheadline).lineLimit(2)
                Button(action: open) {
                    Label(isBlog ? "See the blog" : "See the post", systemImage: isBlog ? "doc.text" : "play.rectangle")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var options: some View {
        let layout = ask.options.count <= 2 ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            ForEach(Array(ask.options.enumerated()), id: \.element) { index, option in
                let label = Text(busy == option ? "Sending…" : option).frame(maxWidth: .infinity)
                if index == 0 {
                    Button { tap(option) } label: { label }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .disabled(busy != nil)
                } else {
                    Button { tap(option) } label: { label }
                        .buttonStyle(.bordered)
                        .disabled(busy != nil)
                }
            }
        }
    }

    private func tap(_ option: String) {
        if ask.needsConfirm(option) {
            confirming = option
        } else {
            Task { await send(option) }
        }
    }

    private func send(_ option: String) async {
        busy = option
        failure = await app.feed.answer(ask, option: option, app: app)
        busy = nil
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// What their tap started on the Mac: "Saving…", then what happened, with OK to clear it.
struct AgentAskResultRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let result: AgentAskResult
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentAvatar(agentId: result.agent, symbolName: "person.crop.circle", size: 26)
                Text(result.agentName).font(.caption.weight(.semibold))
                Spacer()
                Text("You chose “\(result.answer)”").font(.caption).foregroundStyle(.secondary)
            }
            Text(result.title).font(.subheadline.weight(.semibold))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                switch result.state {
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Text(result.state == .running ? "Saving… \(result.message)" : result.message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if result.state != .running {
                HStack(spacing: 10) {
                    if let link = result.link {
                        Button { openURL(link) } label: { Text("Open").frame(maxWidth: .infinity) }
                            .buttonStyle(.bordered)
                    }
                    Button {
                        Task {
                            busy = true
                            failure = await app.feed.dismiss(result, app: app)
                            busy = false
                        }
                    } label: { Text("OK").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .disabled(busy)
                }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Ready for your review

struct ReviewCard: View {
    @Environment(AppModel.self) private var app
    let card: BoardCard
    /// Opens the detail page (nil on the detail page itself).
    var onOpen: (() -> Void)? = nil
    private var inDetail: Bool { onOpen == nil }
    @State private var busy = false
    @State private var failure: String?
    @State private var confirmApprove = false
    @State private var showSendBack = false
    @State private var confirmDiscard = false

    private var isBlog: Bool { card.kind == "blogs" }
    private var title: (title: String, version: String) { BoardFeedRules.title(card) }
    private var brand: String { isBlog ? card.site : (card.raw["post_now_brand"]?.stringValue ?? card.brand) }

    private var when: String { BoardFeedRules.when(card, today: app.feed.today) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isBlog && !card.previews.isEmpty, let onOpen {
                // The picture on the left (swipe through a carousel), the words beside it, so the
                // space next to a video isn't empty.
                HStack(alignment: .top, spacing: 12) {
                    SwipeImages(paths: card.previews, videoCount: card.videoCount, onOpen: onOpen)
                        .accessibilityLabel("Open \(title.title)")
                    VStack(alignment: .leading, spacing: 6) {
                        ViewThatFits(in: .horizontal) {
                            BrandLine(brand: brand, when: when)
                            VStack(alignment: .leading, spacing: 2) {
                                BrandLine(brand: brand, when: "")
                                if !when.isEmpty { Text(when).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        titleLine
                        if !card.caption.isEmpty {
                            Text(card.caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(6)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                if !isBlog && card.localVideoURL != nil, let onOpen {
                    Button(action: onOpen) {
                        Label("Watch the video", systemImage: "play.rectangle.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
                BrandLine(brand: brand, when: when)
                titleLine
                if !card.caption.isEmpty && !inDetail {
                    Text(card.caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                } else if isBlog {
                    Text("Blog PR: approving lets QA merge it once its reviews and checks pass.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if card.mediaMatchesManifest == false {
                Label("These files differ from the packaged manifest. Check before approving.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let block = card.approvalBlock {
                Label(block, systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Button {
                    confirmApprove = true
                } label: {
                    Text(busy ? "Sending…" : isBlog ? "Approve merge" : "Approve").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(busy || card.approvalBlock != nil || card.approvalIdentity.isEmpty)
                Button {
                    showSendBack = true
                } label: {
                    Text("Send back").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(busy || card.approvalIdentity.isEmpty)
                if !isBlog {
                    // Approve, make changes, or discard (don't post, don't replace).
                    Button(role: .destructive) {
                        confirmDiscard = true
                    } label: {
                        Text("Discard").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(busy || card.approvalIdentity.isEmpty)
                }
                if isBlog, let url = URL(string: card.prURL), !card.prURL.isEmpty {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square").font(.title3) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Open the PR")
                } else if !isBlog, card.previews.isEmpty, let onOpen {
                    // With pictures, tapping the picture opens the details, so the row keeps room for three buttons.
                    Button(action: onOpen) {
                        Image(systemName: "doc.text.magnifyingglass").font(.title3)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Details")
                }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
        .alert(isBlog ? "Approve merging PR \(BoardFeedRules.when(card, today: app.feed.today))?" : "Approve “\(title.title)”?",
               isPresented: $confirmApprove) {
            Button(isBlog ? "Approve merge" : "Approve") { Task { await decide(.approve, note: nil) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isBlog ? "QA merges it once its reviews and checks pass. A new commit needs your OK again."
                 : "This is your final OK. It posts at its time (\(BoardFeedRules.when(card, today: app.feed.today))), or in the next open spot if that time has passed.")
        }
        .alert("Discard “\(title.title)”?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive) {
                Task {
                    busy = true
                    failure = await app.feed.discard(card, app: app)
                    busy = false
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(discardMessage)
        }
        .sheet(isPresented: $showSendBack) {
            SendBackSheet(title: title.title, earlier: ChangeRequests.thread(card.id, in: app.feed.changes).reversed()) { note in
                await decide(.changes, note: note)
            }
        }
    }

    private var discardMessage: String {
        let slot = BoardFeedRules.when(card, today: app.feed.today)
        return (slot.isEmpty ? "It won't be posted" : "Nothing posts at \(slot)")
            + ", the agent doesn't make a new version, and nothing else fills that slot."
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title.title).font(.body.weight(.semibold))
            if !title.version.isEmpty {
                Text(title.version).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            // New since the owner asked for changes on this post.
            if case .newSinceAsk? = ChangeRequests.versionNote(card, in: app.feed.changes) {
                Text("Updated")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .foregroundStyle(.green)
                    .background(Color.green.opacity(0.14), in: Capsule())
            }
        }
    }

    @discardableResult
    private func decide(_ choice: BoardClient.Decision, note: String?) async -> String? {
        busy = true
        failure = await app.feed.decide(card, choice, note: note, app: app)
        busy = false
        return failure
    }
}

struct SendBackSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    /// What the owner already asked on this post, newest first, so the owner doesn't ask twice.
    var earlier: [ChangeRequest] = []
    /// The note becomes a rule for future posts too.
    @State private var rule = false
    let send: (String) async -> String?
    @State private var note = ""
    @State private var busy = false
    @State private var failure: String?
    /// Say what should change instead of typing it, like in chat.
    @State private var voice = VoiceTyping()
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 8) {
                        TextField("What should change? Type, or tap the mic and say it.", text: $note, axis: .vertical)
                            .lineLimit(4...10)
                            .focused($focused)
                        MicButton(voice: voice, text: $note, size: .title2)
                    }
                    VoiceStatusLine(voice: voice, text: $note)
                    Toggle("Use on all future posts", isOn: $rule)
                } footer: {
                    Text(rule ? "The agent makes a new version with your note and saves it as a rule for future posts."
                              : "The agent makes a new version with your note; it comes back here for your OK.")
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(.red).font(.footnote) }
                }
                if !earlier.isEmpty {
                    Section("You already asked on this post") {
                        ForEach(earlier) { request in
                            ChangeRow(request: request)
                        }
                    }
                }
            }
            .navigationTitle("Send back “\(title)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Send") {
                            Task {
                                busy = true
                                await voice.reset()
                                failure = await send(ChangeRequest.note(note, rule: rule))
                                busy = false
                                if failure == nil { dismiss() }
                            }
                        }
                        .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onAppear { focused = true }
            .onChange(of: note) { _, newValue in voice.textChanged(newValue) }
            .onDisappear { Task { await voice.reset() } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A post's pictures one at a time: swipe for the next one of a carousel, tap to open the post.
struct SwipeImages: View {
    let paths: [String]
    let videoCount: Int
    var size = CGSize(width: 150, height: 188)
    let onOpen: () -> Void
    @State private var page: Int? = 0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 0) {
                ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                    BoardImage(path: path)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onOpen)
                        .id(index)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if (page ?? 0) == 0 && videoCount > 0 {
                Label(videoCount > 1 ? "\(videoCount) videos" : "Video", systemImage: "play.fill")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if paths.count > 1 {
                PageDots(count: paths.count, current: page ?? 0)
                    .padding(.bottom, 6)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(paths.count > 1 ? "Picture \((page ?? 0) + 1) of \(paths.count)" : "")
        .accessibilityAction(.default, onOpen)
    }
}

/// Which picture of a carousel is showing: dots, or "3/12" when there are many.
struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        Group {
            if count <= 8 {
                HStack(spacing: 4) {
                    ForEach(0..<count, id: \.self) { index in
                        Circle().fill(index == current ? Color.white : Color.white.opacity(0.45))
                            .frame(width: 6, height: 6)
                    }
                }
            } else {
                Text("\(current + 1)/\(count)").font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(.black.opacity(0.45), in: Capsule())
    }
}

/// A board `/asset` image loaded with their sign-in.
struct BoardImage: View {
    @Environment(AppModel.self) private var app
    let path: String
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color(.tertiarySystemFill))
                if loaded {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
        }
        .task(id: path) {
            if let data = await app.feed.asset(path, app: app) { image = UIImage(data: data) }
            loaded = true
        }
    }
}

struct ReviewDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// The version on screen. A newer one on the board shows a button to switch to it, rather than changing the video
    /// while the owner watches.
    @State private var card: BoardCard
    /// After a message the post waits on the agent and leaves the Feed; the page stays open for the chat.
    @State private var messaged = false

    init(card: BoardCard) {
        _card = State(initialValue: card)
    }

    var body: some View {
        List {
            // One media area: the video when there is one, otherwise the pictures to swipe through.
            if card.localVideoURL != nil {
                Section {
                    ReviewVideoPlayer(card: card)
                        .id(card.version)
                        .listRowInsets(EdgeInsets())
                }
            } else if !card.previews.isEmpty {
                Section {
                    TabView {
                        ForEach(Array(card.previews.enumerated()), id: \.offset) { _, path in
                            BoardImage(path: path)
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .tabViewStyle(.page)
                    .frame(height: 420)
                    .listRowInsets(EdgeInsets())
                    .id(card.version)
                }
            }
            Section {
                VersionBar(card: card, latest: app.feed.card(card.id), checked: app.feed.lastRefreshed,
                           note: ChangeRequests.versionNote(card, in: app.feed.changes)) { newer in
                    card = newer
                }
            }
            Section("Caption") {
                Text(card.caption.isEmpty ? "No caption" : card.caption).textSelection(.enabled)
            }
            if !card.firstComment.isEmpty {
                Section("First comment") { Text(card.firstComment).textSelection(.enabled) }
            }
            if let url = URL(string: card.reviewURL), !card.reviewURL.isEmpty {
                Section { Link("Open the review files", destination: url) }
            }
            Section {
                ReviewCard(card: card)
            }
            // Chat with the agent about this post, and see what the owner already asked.
            Section {
                ForEach(ChangeRequests.thread(card.id, in: app.feed.changes)) { request in
                    ChangeRow(request: request)
                }
                PostMessageComposer(slot: card.id) { messaged = true }
            } header: {
                Text("Messages with the agent")
            } footer: {
                Text("Ask for a change without sending the whole post back. The agent answers here and in Changes you asked for.")
            }
        }
        .navigationTitle(BoardFeedRules.title(card).title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await app.feed.refresh(app: app) }
        .task {
            // Check for a newer version as the page opens.
            if let last = app.feed.lastRefreshed, Date().timeIntervalSince(last) < 20 { return }
            await app.feed.refresh(app: app)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await app.feed.refresh(app: app) } }
        }
        .onChange(of: app.feed.reviews.contains { $0.id == card.id }) { _, stillWaiting in
            if !stillWaiting && !messaged { dismiss() }   // decided: back to the Feed
        }
    }
}

/// Which version is on screen and how it stands: its number and when it was made, whether it's the latest on the
/// board, and whether it's new since their last change request or the same one the owner asked to change.
struct VersionBar: View {
    let card: BoardCard
    /// The board's current card for this post, nil when the post left the board.
    let latest: BoardCard?
    let checked: Date?
    let note: ChangeRequests.VersionNote?
    let showLatest: (BoardCard) -> Void

    private var name: String {
        let version = BoardFeedRules.title(card).version
        return version.isEmpty ? "This version" : "Version " + version.dropFirst()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(.headline)
                if let made = card.madeAt {
                    Text("made " + made.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let latest, latest.version == card.version {
                    Label("Latest", systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }
            if let latest, latest.version != card.version {
                Button {
                    showLatest(latest)
                } label: {
                    Label("A newer version is ready. Show it", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
            switch note {
            case .newSinceAsk(let at)?:
                Label("New since you asked for changes " + Self.when(at), systemImage: "sparkles")
                    .font(.subheadline).foregroundStyle(.green)
            case .sameAsAsked(let at, let open)?:
                Label(open ? "You asked for changes on this version " + Self.when(at) + ". The new one isn't here yet."
                           : "This is the version you asked to change " + Self.when(at) + ".",
                      systemImage: "clock")
                    .font(.subheadline).foregroundStyle(.orange)
            case nil:
                EmptyView()
            }
            if let checked {
                Text("Checked " + checked.formatted(.relative(presentation: .named)) + ". Pull down to check again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func when(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    }
}

// MARK: - Sales batch

struct SalesBatchSection: View {
    @Environment(AppModel.self) private var app
    @State private var confirmApprove = false
    @State private var confirmWithdraw = false
    @State private var busy = false
    @State private var failure: String?

    private var feed: FeedModel { app.feed }

    var body: some View {
        Section {
            ForEach(feed.pendingSales) { email in
                NavigationLink {
                    SalesEmailView(email: email)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(email.business.isEmpty ? email.to : email.business).font(.subheadline.weight(.semibold))
                        Text(email.subject).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if !feed.pendingSales.isEmpty {
                Button {
                    confirmApprove = true
                } label: {
                    Label(busy ? "Sending…" : "Approve all \(feed.pendingSales.count)", systemImage: "paperplane")
                        .font(.body.weight(.semibold))
                }
                .disabled(busy)
                .alert("Approve \(feed.pendingSales.count) sales email\(feed.pendingSales.count == 1 ? "" : "s")?",
                       isPresented: $confirmApprove) {
                    Button("Approve and send at the run hour") { Task { await run { await feed.approveSales(app: app) } } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(approveMessage)
                }
            }
            if !feed.approvedSales.isEmpty {
                Button(role: .destructive) {
                    confirmWithdraw = true
                } label: {
                    Label("Withdraw \(feed.approvedSales.count) approved, not sent yet", systemImage: "arrow.uturn.backward")
                }
                .disabled(busy)
                .alert("Withdraw \(feed.approvedSales.count) approved email\(feed.approvedSales.count == 1 ? "" : "s")?",
                       isPresented: $confirmWithdraw) {
                    Button("Withdraw", role: .destructive) { Task { await run { await feed.withdrawSales(app: app) } } }
                    Button("Keep", role: .cancel) {}
                }
            }
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            if feed.pendingSales.isEmpty {
                FeedHeader(title: "Sales emails approved", count: feed.approvedSales.count, symbol: "paperplane")
            } else {
                FeedHeader(title: "Sales emails to approve", count: feed.pendingSales.count, symbol: "paperplane")
            }
        } footer: {
            if !footer.isEmpty { Text(footer) }
        }
    }

    private var approveMessage: String {
        var text = "They go out at the next send hour"
        if let hours = feed.sales?.runHours, !hours.isEmpty { text += " (\(hours))" }
        text += ". You can withdraw them here until they're sent."
        if feed.sales?.sendEnabled == false { text += " Sending is off on the board right now, so nothing goes out until it's on." }
        return text
    }

    private var footer: String {
        var text = feed.pendingSales.isEmpty ? "They go out at the next send hour." : ""
        if feed.sales?.sendEnabled == false { text += (text.isEmpty ? "" : " ") + "Sending is off on the board." }
        return text
    }

    private func run(_ work: () async -> String?) async {
        busy = true
        failure = await work()
        busy = false
    }
}

struct SalesEmailView: View {
    let email: BoardSales.Email

    var body: some View {
        List {
            Section {
                LabeledContent("To", value: email.to)
                if !email.business.isEmpty { LabeledContent("Business", value: email.business) }
                if !email.step.isEmpty { LabeledContent("Step", value: email.step) }
            }
            Section("Subject") { Text(email.subject).textSelection(.enabled) }
            Section("Email") {
                Text(email.bodyText.isEmpty ? "The board didn't include the text." : email.bodyText)
                    .font(.callout)
                    .textSelection(.enabled)
            }
        }
        .navigationTitle(email.business.isEmpty ? "Sales email" : email.business)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The review video: downloaded once with their board sign-in (Caches, two days), then played here.
struct ReviewVideoPlayer: View {
    @Environment(AppModel.self) private var app
    let card: BoardCard
    @State private var player: AVPlayer?
    @State private var failure: String?
    @State private var loading = false

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if loading {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Loading the video…").font(.footnote).foregroundStyle(.white.opacity(0.8))
                }
            } else {
                Button {
                    Task { await load() }
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "play.circle.fill").font(.system(size: 56))
                        Text(failure ?? "Play video").font(.footnote.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(failure.map { "Play video. \($0)" } ?? "Play video")
            }
        }
        .frame(height: 520)
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        guard player == nil, !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let file = try await app.feed.video(card, app: app)
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            let player = AVPlayer(url: file)
            self.player = player
            player.play()
        } catch {
            failure = error.localizedDescription
        }
    }
}
