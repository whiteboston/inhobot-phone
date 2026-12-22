import AVKit
import InhoBotCore
import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// More > Drop folder: what agents leave in `~/Drop` on the Mac, newest first. Markdown, text and video open here;
/// images, PDFs, audio and Office files open in Quick Look (zoom, pages, share). Nothing is deleted from here. The
/// + sends their photos, videos and files to `~/Drop/From-Jamie` for the agents.
struct DropFolderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var search = ""
    // Brand folders, newest first, a type filter and search by name. Remembered.
    @AppStorage("dropBrand") private var savedBrand = ""
    @AppStorage("dropType") private var savedType = DropType.all.rawValue
    @AppStorage("dropSort") private var savedSort = DropSort.newest.rawValue
    @State private var pickingPhotos = false
    @State private var pickingFiles = false
    @State private var photoItems: [PhotosPickerItem] = []

    private static let allBrands = "All"

    var body: some View {
        @Bindable var drop = app.drop
        List {
            if let upload = drop.upload {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(upload.count > 1 ? "Sending \(upload.index) of \(upload.count): \(upload.name)" : "Sending \(upload.name)")
                            .font(.subheadline)
                            .lineLimit(1)
                        ProgressView(value: upload.fraction)
                        Text("Keep the app open until it's sent.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if drop.preparing > 0 {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(drop.preparing == 1 ? "Getting your file ready…" : "Getting \(drop.preparing) files ready…")
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let note = drop.uploadNote {
                Section {
                    Label(note, systemImage: drop.uploadFailed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(drop.uploadFailed ? .red : .green)
                }
            }
            if let error = drop.loadError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
            if let error = drop.openError {
                Section {
                    Label(error, systemImage: "xmark.octagon.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if let listing = drop.listing {
                let brands = listing.brandCounts()
                let brand = brands.first(where: { $0.brand.rawValue == savedBrand })?.brand
                let types = listing.typeCounts(brand: brand)
                let type = types.first(where: { $0.type.rawValue == savedType })?.type ?? .all
                let files = listing.shown(brand: brand, type: type, search: search, sort: DropSort(rawValue: savedSort) ?? .newest)
                if listing.files.count > 0 {
                    Section {
                        FeedFilterBar(choices: [(Self.allBrands, listing.files.count)] + brands.map { ($0.brand.rawValue, $0.count) },
                                      selected: brand?.rawValue ?? Self.allBrands) { savedBrand = $0 == Self.allBrands ? "" : $0 }
                        if types.count > 1 {
                            FeedFilterBar(choices: [(DropType.all.rawValue, types.reduce(0) { $0 + $1.count })] + types.map { ($0.type.rawValue, $0.count) },
                                          selected: type.rawValue) { savedType = $0 }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                Section {
                    if files.isEmpty {
                        Text(!search.isEmpty ? "No file matches “\(search)”." : listing.files.isEmpty ? "Nothing here yet." : "No files here.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(files) { file in
                        if file.opensInApp {
                            NavigationLink(value: MoreRoute.dropFile(file)) { DropFileRow(file: file, opening: false) }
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
                    footer(listing)
                }
            } else if drop.isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading the drop folder…").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Drop folder")
        .searchable(text: $search, prompt: "Search by name")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { pickingPhotos = true } label: { Label("Photos and videos", systemImage: "photo.on.rectangle") }
                    Button { pickingFiles = true } label: { Label("Files", systemImage: "folder") }
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(drop.upload != nil || drop.preparing > 0)
                .accessibilityLabel("Send files to the Mac")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $savedSort) {
                        ForEach(DropSort.allCases, id: \.rawValue) { sort in
                            Text(sort == .name ? "Name (A to Z)" : sort == .newest ? "Newest first" : "Oldest first").tag(sort.rawValue)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort: \(savedSort)")
            }
        }
        .refreshable { await drop.refresh(app: app) }
        .task {
            drop.loadCached(app: app)
            await drop.refresh(app: app)
            // New files show up on their own while the folder is open, no pull-down needed.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if Task.isCancelled { break }
                if scenePhase == .active, drop.preview == nil, drop.opening == nil { await drop.refresh(app: app) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await drop.refresh(app: app) } }
        }
        .quickLookPreview($drop.preview)
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 20,
                      matching: .any(of: [.images, .videos]))
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task { await sendFiles(urls) }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await sendPhotos(items) }
        }
    }

    /// Photos and videos come out of the library as files of their own (a video is never loaded whole into memory).
    private func sendPhotos(_ items: [PhotosPickerItem]) async {
        app.drop.preparing(items.count)
        var urls: [URL] = []
        for item in items {
            do {
                if let picked = try await item.loadTransferable(type: PickedMedia.self) { urls.append(picked.url) }
            } catch {
                urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
                app.drop.failedToPrepare("A photo or video couldn't be read, so nothing was sent: \(error.localizedDescription)")
                return
            }
        }
        if urls.isEmpty {
            app.drop.failedToPrepare("Those couldn't be read, so nothing was sent.")
            return
        }
        showSent(await app.drop.send(urls, app: app))
    }

    private func sendFiles(_ picked: [URL]) async {
        app.drop.preparing(picked.count)
        var urls: [URL] = []
        for url in picked {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                urls.append(try DropFolderModel.stage(url))
            } catch {
                urls.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
                app.drop.failedToPrepare("\(url.lastPathComponent) couldn't be read, so nothing was sent.")
                return
            }
        }
        showSent(await app.drop.send(urls, app: app))
    }

    /// After a send, show what the owner sent.
    private func showSent(_ ok: Bool) {
        guard ok, !app.digest.isSample else { return }
        savedBrand = DropBrand.fromYou.rawValue
        savedType = DropType.all.rawValue
        search = ""
    }

    private func footer(_ listing: DropListing) -> some View {
        var lines = ["Agents save files to \(listing.displayFolder) on the Mac. Tap + to send yours; they go in From-Jamie."]
        if listing.truncated { lines.append("Showing the newest \(listing.files.count) files.") }
        if let refreshed = app.drop.lastRefreshed {
            lines.append("Updated \(refreshed.formatted(.relative(presentation: .named))).")
        }
        return Text(lines.joined(separator: " "))
    }
}

struct DropFileRow: View {
    let file: DropFile
    let opening: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: Self.symbol(file.kind))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Self.tint(file.kind), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).lineLimit(2)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if opening { ProgressView() }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(opening ? "Downloading" : "")
    }

    private var detail: String {
        var parts: [String] = []
        if !file.folder.isEmpty { parts.append(file.folder) }
        parts.append(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
        parts.append(file.modifiedDate.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        return parts.joined(separator: " · ")
    }

    static func symbol(_ kind: DropFile.Kind) -> String {
        switch kind {
        case .markdown: "doc.richtext"
        case .text: "doc.plaintext"
        case .image: "photo"
        case .video: "play.rectangle.fill"
        case .audio: "waveform"
        case .pdf: "doc.text.fill"
        case .other: "doc"
        }
    }

    static func tint(_ kind: DropFile.Kind) -> Color {
        switch kind {
        case .markdown: .blue
        case .text: .gray
        case .image: .teal
        case .video: .purple
        case .audio: .pink
        case .pdf: .red
        case .other: .brown
        }
    }
}

/// One Markdown, text or video file, downloaded once with their board sign-in and shown here.
struct DropFileView: View {
    @Environment(AppModel.self) private var app
    let file: DropFile

    private enum Content {
        case markdown([MarkdownBlock])
        case text(String, cut: Bool)
        case video(AVPlayer)
    }

    @State private var content: Content?
    @State private var local: URL?
    @State private var failure: String?

    /// A longer file is cut on screen; Share gives the whole file.
    private static let textLimit = 200_000

    var body: some View {
        Group {
            switch content {
            case .markdown(let blocks):
                ScrollView { MarkdownDocument(blocks: blocks).padding() }
            case .text(let text, let cut):
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if cut {
                            Text("Showing the first part. Share to open the whole file.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding()
                }
            case .video(let player):
                VideoPlayer(player: player)
                    .background(Color.black)
                    .ignoresSafeArea(edges: .bottom)
            case nil:
                if let failure {
                    ContentUnavailableView {
                        Label("Couldn't open it", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Try again") { Task { await load() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Downloading \(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))…")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let local {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: local) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share")
                }
            }
        }
        .task { await load() }
        .onDisappear {
            if case .video(let player) = content { player.pause() }
        }
    }

    private func load() async {
        guard content == nil else { return }
        failure = nil
        do {
            let url = try await app.drop.localFile(file, app: app)
            local = url
            switch file.kind {
            case .video:
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                let player = AVPlayer(url: url)
                content = .video(player)
                player.play()
            case .markdown:
                let text = try Self.read(url)
                content = .markdown(await Task.detached { MarkdownBlock.parse(text.text) }.value)
            default:
                let text = try Self.read(url)
                content = .text(text.text, cut: text.cut)
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    private static func read(_ url: URL) throws -> (text: String, cut: Bool) {
        let data = try Data(contentsOf: url)
        let text = String(decoding: data, as: UTF8.self)
        guard text.count > textLimit else { return (text, false) }
        return (String(text.prefix(textLimit)), true)
    }
}

/// Markdown laid out block by block: headings, paragraphs, lists and checklists, quotes, code and tables.
struct MarkdownDocument: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { index in
                block(blocks[index], first: index == 0)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func block(_ block: MarkdownBlock, first: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(MessageBubble.render(text))
                .font(Self.headingFont(level))
                .padding(.top, first ? 0 : 6)
        case .paragraph(let text):
            Text(MessageBubble.render(text))
        case .listItem(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(MessageBubble.render(text))
            }
            .padding(.leading, CGFloat(min(indent, 4)) * 18)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color.blue.opacity(0.5)).frame(width: 3)
                Text(MessageBubble.render(text)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .padding(12)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    ForEach(rows.indices, id: \.self) { index in
                        GridRow {
                            ForEach(rows[index].indices, id: \.self) { cell in
                                Text(MessageBubble.render(rows[index][cell]))
                                    .font(index == 0 ? .subheadline.weight(.semibold) : .subheadline)
                            }
                        }
                        if index == 0 && rows.count > 1 { Divider() }
                    }
                }
                .padding(12)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .rule:
            Divider()
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title.bold()
        case 2: .title2.bold()
        case 3: .title3.weight(.semibold)
        default: .headline
        }
    }
}


/// A photo or video picked from the library, as its own file in the outbox (`DropFolderModel.stage`).
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in PickedMedia(url: try DropFolderModel.stage(received.file)) }
        FileRepresentation(importedContentType: .image) { received in PickedMedia(url: try DropFolderModel.stage(received.file)) }
    }
}
