import InhoBotCore
import QuickLook
import SwiftUI

/// A chat's files: what its agent saved on the Mac in `~/Drop/<project folder>`, or `~/Drop/Chats/<Agent>` for an
/// agent's own chat, newest first. Markdown, text and video open here; the rest in Quick Look.
struct ChatFilesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: AgentListItem

    private var folder: String { item.filesFolder }
    private var agentName: String { item.project?.agentName ?? item.displayName }

    private var files: [DropFile] {
        (app.drop.listing?.files ?? [])
            .filter { $0.folder == folder || $0.folder.hasPrefix(folder + "/") }
            .sorted { $0.modified > $1.modified }
    }

    var body: some View {
        @Bindable var drop = app.drop
        NavigationStack {
            List {
                if let error = drop.openError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                Section {
                    if files.isEmpty {
                        Text(drop.isLoading ? "Loading…" : "No files yet. In the chat, ask \(agentName) to \u{201C}save it to my files\u{201D}.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(files) { file in
                        if file.opensInApp {
                            NavigationLink(value: file) { DropFileRow(file: file, opening: false) }
                        } else {
                            Button {
                                Task { await drop.openInQuickLook(file, app: app) }
                            } label: {
                                DropFileRow(file: file, opening: drop.opening == file.path)
                            }
                            .foregroundStyle(.primary)
                            .disabled(drop.opening != nil)
                        }
                    }
                } footer: {
                    Text("On the Mac: Drop › \(folder.replacingOccurrences(of: "/", with: " › "))").font(.caption)
                }
            }
            .navigationTitle("\(item.displayName) files")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: DropFile.self) { file in
                DropFileView(file: file)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .refreshable { await drop.refresh(app: app) }
            .task {
                drop.loadCached(app: app)
                await drop.refresh(app: app)
            }
            .quickLookPreview($drop.preview)
        }
    }
}
