import Foundation
import InhoBotCore
import Observation
import UIKit

/// The drop folder: files agents leave in `~/Drop` on the Mac, to read, watch or preview here. The list opens at once
/// from the last copy (`BoardCache`) and refreshes on every open. A file is downloaded once per version into Caches
/// (unreadable while the phone is locked, removed after two days or on sign-out).
@MainActor
@Observable
final class DropFolderModel {
    private(set) var listing: DropListing?
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var lastRefreshed: Date?
    /// The file being downloaded for Quick Look.
    private(set) var opening: String?
    /// Shown in Quick Look while set.
    var preview: URL?
    var openError: String?

    /// What the owner is sending to the Mac (`~/Drop/From-Jamie`), one file at a time.
    struct Upload: Equatable {
        var name: String
        var index: Int
        var count: Int
        var fraction: Double
    }
    private(set) var upload: Upload?
    /// Photos being copied out of the library before they send (a big video can take a moment).
    private(set) var preparing = 0
    /// The last send's result: what went, or what didn't.
    private(set) var uploadNote: String?
    private(set) var uploadFailed = false

    @ObservationIgnored private var generation = 0

    static var downloads: URL { URL.cachesDirectory.appending(path: "DropFiles", directoryHint: .isDirectory) }

    func reset() {
        generation += 1
        listing = nil
        loadError = nil
        lastRefreshed = nil
        opening = nil
        preview = nil
        openError = nil
        uploadNote = nil
        try? FileManager.default.removeItem(at: Self.downloads)
        try? FileManager.default.removeItem(at: Self.outbox)
    }

    // MARK: Sending files to the Mac

    /// Copies waiting to go, in this app's temporary folder; removed once sent (or not).
    static var outbox: URL { FileManager.default.temporaryDirectory.appending(path: "DropUpload", directoryHint: .isDirectory) }

    /// A private copy of a picked file, under its own name, so it can be sent after the picker lets go of it.
    nonisolated static func stage(_ source: URL) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "DropUpload/" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: source.lastPathComponent.isEmpty ? "file" : source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    func preparing(_ count: Int) {
        preparing = max(0, count)
        if count > 0 {
            uploadNote = nil
            uploadFailed = false
        }
    }

    func failedToPrepare(_ message: String) {
        preparing = 0
        uploadNote = message
        uploadFailed = true
    }

    /// Sends their files to `~/Drop/From-Jamie`, one at a time, then refreshes the list. Returns true when all went.
    @discardableResult
    func send(_ files: [URL], app: AppModel) async -> Bool {
        preparing = 0
        guard !files.isEmpty, upload == nil else { return false }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        uploadNote = nil
        uploadFailed = false
        if app.digest.isSample {
            // Sample mode has no Mac: show the progress, send nothing.
            for (index, file) in files.enumerated() {
                for step in 0...4 {
                    upload = Upload(name: file.lastPathComponent, index: index + 1, count: files.count, fraction: Double(step) / 4)
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            upload = nil
            uploadNote = "Sample mode: nothing was sent."
            return true
        }
        guard let client = await app.digest.readyClient() else {
            uploadNote = "Sign in to the Ops board first."
            uploadFailed = true
            return false
        }
        var sent: [String] = []
        for (index, file) in files.enumerated() {
            upload = Upload(name: file.lastPathComponent, index: index + 1, count: files.count, fraction: 0)
            do {
                let saved = try await client.uploadDropFile(file, name: file.lastPathComponent) { [weak self] fraction in
                    Task { @MainActor in
                        if self?.upload?.name == file.lastPathComponent { self?.upload?.fraction = fraction }
                    }
                }
                sent.append(saved.name)
            } catch {
                upload = nil
                uploadFailed = true
                let why = (error as? BoardError).map(DigestModel.describe) ?? error.localizedDescription
                uploadNote = (sent.isEmpty ? "" : "Sent \(sent.count). ") + "\(file.lastPathComponent) didn't send: \(why)"
                await refresh(app: app)
                return false
            }
        }
        upload = nil
        uploadNote = sent.count == 1 ? "Sent \(sent[0]) to the Mac." : "Sent \(sent.count) files to the Mac."
        await refresh(app: app)
        return true
    }

    func loadCached(app: AppModel) {
        guard listing == nil, !app.digest.isSample, let saved = app.digest.boardClient?.cachedDropListing() else { return }
        listing = saved.listing
        lastRefreshed = saved.savedAt
    }

    func refresh(app: AppModel) async {
        if isLoading { return }
        generation += 1
        let mine = generation
        if app.digest.isSample {
            listing = MockBoardData.dropListing()
            loadError = nil
            lastRefreshed = Date()
            return
        }
        guard let client = await app.digest.readyClient() else {
            if listing == nil {
                loadError = app.digest.signIn == .signedOut
                    ? "Sign in to the Ops board in Settings to see the drop folder."
                    : DigestModel.describe(.signInUnreadable)
            }
            return
        }
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let fresh = try await client.dropListing()
            guard mine == generation else { return }
            listing = fresh
            loadError = nil
            lastRefreshed = Date()
        } catch let error as BoardError {
            guard mine == generation else { return }
            if error == .sessionExpired || error == .notSignedIn { await app.digest.refreshSignIn() }
            loadError = DigestModel.describe(error)
        } catch {
            guard mine == generation else { return }
            loadError = error.localizedDescription
        }
    }

    /// Downloads the file for Quick Look (images, PDFs, audio, Office files), then shows it.
    func openInQuickLook(_ file: DropFile, app: AppModel) async {
        guard opening == nil else { return }
        opening = file.path
        openError = nil
        defer { opening = nil }
        do {
            preview = try await localFile(file, app: app)
        } catch {
            openError = "\(file.name): \(error.localizedDescription)"
        }
    }

    /// The file on this iPhone, downloaded once per version.
    func localFile(_ file: DropFile, app: AppModel) async throws -> URL {
        let manager = FileManager.default
        let folder = Self.downloads.appending(path: file.cacheKey, directoryHint: .isDirectory)
        let target = folder.appending(path: file.safeName)
        if manager.fileExists(atPath: target.path) { return target }
        Self.prune()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            if app.digest.isSample {
                try Self.writeSample(file, to: target)
            } else {
                guard let client = app.digest.boardClient else { throw DropError("Sign in to the Ops board first.") }
                do {
                    try await client.downloadDropFile(file, to: target)
                } catch let error as BoardError {
                    throw DropError(DigestModel.describe(error))
                }
            }
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
        try? manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
        return target
    }

    struct DropError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static func prune() {
        let old = Date().addingTimeInterval(-2 * 86_400)
        let folders = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < old { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Mock mode: made-up files written here, so every viewer can be tried without the board.
    private static func writeSample(_ file: DropFile, to target: URL) throws {
        switch file.kind {
        case .markdown, .text:
            try Data((MockBoardData.dropText(file.path) ?? "Sample file").utf8).write(to: target)
        case .image:
            let size = CGSize(width: 1170, height: 2000)
            let image = UIGraphicsImageRenderer(size: size).image { context in
                UIColor.systemBlue.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                UIColor.white.setFill()
                context.fill(CGRect(x: 80, y: 260, width: size.width - 160, height: 900))
                ("Sample screenshot" as NSString).draw(at: CGPoint(x: 120, y: 120), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 72, weight: .bold), .foregroundColor: UIColor.white,
                ])
            }
            guard let data = image.pngData() else { throw DropError("Couldn't draw the sample image.") }
            try data.write(to: target)
        case .pdf:
            let page = CGRect(x: 0, y: 0, width: 612, height: 792)
            let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
                context.beginPage()
                ("Ranking summary (sample)\n\nSample Realty: 2 of 3 on Google page 1.\nExample Homes: 3 of 3." as NSString)
                    .draw(in: page.insetBy(dx: 60, dy: 60), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
            try data.write(to: target)
        case .video, .audio, .other:
            throw DropError("Videos and audio play from the board in Live mode. Mock mode has none.")
        }
    }
}
