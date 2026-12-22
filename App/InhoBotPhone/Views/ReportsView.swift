import InhoBotCore
import SwiftUI

/// Reports agents wrote for them to read, newest first. No alerts: a blue dot marks the ones the owner has not opened.
struct ReportsView: View {
    @Environment(AppModel.self) private var app
    @State private var showSignIn = false
    @State private var failure: String?

    private var model: ReportsModel { app.reports }

    var body: some View {
        List {
            if app.digest.signIn == .signedOut {
                Section { Button("Sign in to the Ops board") { showSignIn = true } }
            }
            if let error = model.loadError {
                Section { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            ForEach(AgentPosts.days(model.reports), id: \.title) { day in
                Section(day.title) {
                    ForEach(day.posts) { post in
                        NavigationLink(value: MoreRoute.report(post)) { ReportRow(post: post, isNew: !model.opened.contains(post.id)) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button {
                                    Task { failure = await model.close(post, app: app) }
                                } label: {
                                    Label("Clear", systemImage: "archivebox")
                                }
                                .tint(.gray)
                            }
                    }
                }
            }
            if model.reports.isEmpty && model.loadError == nil && app.digest.signIn != .signedOut {
                if model.lastRefreshed == nil {
                    ProgressView("Reading reports…").frame(maxWidth: .infinity).listRowBackground(Color.clear)
                } else {
                    ContentUnavailableView("No reports yet", systemImage: "doc.text",
                                           description: Text("The agents' reports show up here."))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("Reports")
        .toolbar {
            if model.newReports > 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Mark all read") { model.markAllOpened() }
                }
            }
        }
        .refreshable { await model.refresh(app: app) }
        .task { await model.refreshIfStale(app: app, seconds: 30) }
        .sheet(isPresented: $showSignIn) { BoardSignInView() }
        .alert("Couldn't clear it", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }
}

struct ReportRow: View {
    let post: AgentPost
    var isNew = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(isNew ? Color.blue : Color.clear).frame(width: 9, height: 9).padding(.top, 6)
                .accessibilityLabel(isNew ? "New" : "")
                .accessibilityHidden(!isNew)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(post.agentName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if let date = post.date {
                        Text(date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(post.title).font(.body.weight(isNew ? .semibold : .regular))
                if !post.summary.isEmpty {
                    Text(post.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// One report or problem, in full.
struct AgentPostView: View {
    @Environment(AppModel.self) private var app
    let post: AgentPost
    @State private var blocks: [MarkdownBlock]?
    @State private var failure: String?

    var body: some View {
        Group {
            if let blocks {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(post.title).font(.title2.weight(.bold))
                            Text([post.agentName, post.date?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        MarkdownDocument(blocks: blocks)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn't open it", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Try again") { Task { await load() } }.buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        guard blocks == nil else { return }
        failure = nil
        do {
            let text = try await app.reports.text(of: post, app: app)
            let shown = text.isEmpty ? post.summary : text
            blocks = await Task.detached { MarkdownBlock.parse(shown) }.value
        } catch {
            failure = (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
        }
    }
}
