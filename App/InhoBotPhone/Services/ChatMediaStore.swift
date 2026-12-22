import Foundation
import ImageIO
import InhoBotCore
import UIKit

/// Downloads and keeps the pictures and files agents send (pictures show in the chat).
///
/// Files live in Caches/ChatMedia/<attachment id>/<name>, like review videos and Drop files: the Gateway serves
/// them as immutable, so one download is enough, and iOS may clear the folder when the phone runs low on space
/// (they download again when needed). Decoded bubble pictures are kept in memory as well.
actor ChatMediaStore {
    static let shared = ChatMediaStore()

    /// Downloads one item to a temporary file and returns it (moved into the cache afterwards).
    typealias Fetch = @Sendable (ChatMedia) async throws -> URL

    static var folder: URL { URL.cachesDirectory.appending(path: "ChatMedia", directoryHint: .isDirectory) }

    private var fetch: Fetch?
    private var inflight: [String: Task<URL, Error>] = [:]
    private nonisolated(unsafe) static let pictures: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// Set when the Gateway service starts (live or mock); nil while there is none.
    func configure(_ fetch: Fetch?) {
        self.fetch = fetch
    }

    nonisolated static func localURL(for media: ChatMedia) -> URL {
        folder.appending(path: media.attachmentId, directoryHint: .isDirectory)
            .appending(path: media.fileName, directoryHint: .notDirectory)
    }

    /// The downloaded file, if it is already here.
    nonisolated static func cachedFile(for media: ChatMedia) -> URL? {
        let url = localURL(for: media)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The item on disk, downloading it once (callers asking at the same time share one download).
    func file(for media: ChatMedia) async throws -> URL {
        if let cached = Self.cachedFile(for: media) { return cached }
        if let running = inflight[media.id] { return try await running.value }
        guard let fetch else { throw ChatMediaError.unavailable }
        let destination = Self.localURL(for: media)
        let task = Task<URL, Error> {
            let temporary = try await fetch(media)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) { try? fileManager.removeItem(at: destination) }
            try fileManager.moveItem(at: temporary, to: destination)
            return destination
        }
        inflight[media.id] = task
        defer { inflight[media.id] = nil }
        return try await task.value
    }

    /// The picture scaled to at most `maxPixels` on its long side (bubble or full screen), decoded off the main thread.
    func picture(for media: ChatMedia, maxPixels: Int) async throws -> UIImage {
        let key = "\(media.attachmentId)@\(maxPixels)" as NSString
        if let cached = Self.pictures.object(forKey: key) { return cached }
        let url = try await file(for: media)
        let image = try await Task.detached(priority: .userInitiated) {
            try Self.decode(url, maxPixels: maxPixels)
        }.value
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        Self.pictures.setObject(image, forKey: key, cost: cost)
        return image
    }

    private nonisolated static func decode(_ url: URL, maxPixels: Int) throws -> UIImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw ChatMediaError.unavailable
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ChatMediaError.unavailable
        }
        return UIImage(cgImage: image)
    }

    // MARK: Fetchers

    /// Live: a ticket from `artifacts.download`, then the file from the Gateway's own address.
    static func gatewayFetch(_ service: GatewayChatService) -> Fetch {
        let session = URLSession(configuration: .ephemeral)
        return { media in
            let urls = try await service.mediaURLs(for: media)
            var lastError: Error = ChatMediaError.unavailable
            for url in urls {
                do {
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
                    request.setValue(media.mimeType ?? "*/*", forHTTPHeaderField: "Accept")
                    let (temporary, response) = try await session.download(for: request)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        try? FileManager.default.removeItem(at: temporary)
                        throw ChatMediaError.unavailable
                    }
                    // URLSession deletes its file when this returns: keep it under our own name.
                    let kept = FileManager.default.temporaryDirectory.appending(path: "chat-media-\(UUID().uuidString)")
                    try FileManager.default.moveItem(at: temporary, to: kept)
                    return kept
                } catch {
                    lastError = error
                }
            }
            throw lastError
        }
    }

    /// Mock mode: asks the mock Gateway for its ticket like the live app, then draws a stand-in (the mock has no
    /// web server).
    static func mockFetch(_ service: GatewayChatService) -> Fetch {
        return { media in
            _ = try await service.mediaURLs(for: media)
            try await Task.sleep(for: .milliseconds(400))
            let data = await MainActor.run { MockMedia.data(for: media) }
            let url = FileManager.default.temporaryDirectory.appending(path: "chat-media-\(UUID().uuidString)")
            try data.write(to: url)
            return url
        }
    }
}

/// Stand-in pictures and PDFs for mock mode.
@MainActor
enum MockMedia {
    static func data(for media: ChatMedia) -> Data {
        if media.kind == .document {
            let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
            return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
                context.beginPage()
                let title = (media.name ?? "File") as NSString
                title.draw(at: CGPoint(x: 72, y: 72), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 28)])
                ("Mock mode stand-in." as NSString).draw(at: CGPoint(x: 72, y: 120),
                                                         withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        let ratio = media.aspectRatio ?? 4.0 / 3.0
        let size = ratio >= 1 ? CGSize(width: 1200, height: 1200 / ratio) : CGSize(width: 1200 * ratio, height: 1200)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let label = (media.name ?? "Picture") as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: size.width / 12),
                                                             .foregroundColor: UIColor.white]
            let textSize = label.size(withAttributes: attributes)
            label.draw(at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                       withAttributes: attributes)
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }
    /// Mock mode's post pictures for the Feed (`previews/...` paths in `MockFeedData`): a slide in the brand's colors
    /// with its words, so sample posts don't show empty boxes.
    static func postPreview(path: String) -> Data {
        let slides: [String: (title: String, sub: String, colors: [UIColor])] = [
            "previews/touches/slide1.jpg": ("3 drills your U10s will love", "Save this for practice", [.systemOrange, .systemRed]),
            "previews/touches/slide2.jpg": ("Drill 1: Gate passing", "Pairs · 10 minutes · 1 ball each", [.systemRed, .systemPink]),
            "previews/nbtx/frame.jpg": ("5 holiday markets this weekend", "Your guide to Sampletown", [.systemTeal, .systemBlue]),
        ]
        let slide = slides[path] ?? ("Sample post", "", [.systemTeal, .systemIndigo])
        let size = CGSize(width: 1080, height: 1350)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let colors = slide.colors.map(\.cgColor) as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let title = NSAttributedString(string: slide.title, attributes: [
                .font: UIFont.systemFont(ofSize: 120, weight: .heavy), .foregroundColor: UIColor.white, .paragraphStyle: paragraph])
            title.draw(with: CGRect(x: 80, y: 420, width: size.width - 160, height: 520), options: [.usesLineFragmentOrigin], context: nil)
            let sub = NSAttributedString(string: slide.sub, attributes: [
                .font: UIFont.systemFont(ofSize: 54, weight: .semibold), .foregroundColor: UIColor.white.withAlphaComponent(0.85),
                .paragraphStyle: paragraph])
            sub.draw(with: CGRect(x: 80, y: 1050, width: size.width - 160, height: 120), options: [.usesLineFragmentOrigin], context: nil)
        }
        return image.jpegData(compressionQuality: 0.85) ?? Data()
    }
}
