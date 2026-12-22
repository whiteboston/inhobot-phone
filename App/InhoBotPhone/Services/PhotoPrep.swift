import InhoBotCore
import UIKit

/// A photo picked for the next message, ready to send.
struct DraftPhoto: Identifiable, Equatable {
    let id = UUID()
    let attachment: ChatAttachment
    /// A small JPEG for the composer and the sent bubble.
    let thumbnail: Data
}

enum PhotoPrep {
    /// Default when the Gateway does not say (its own default is 5 MB).
    static let fallbackMaxBytes = 5 * 1024 * 1024

    /// Turns picked image data (HEIC, PNG, JPEG...) into a JPEG that fits
    /// `maxBytes`, shrinking it step by step. nil if it can't be read.
    static func prepare(_ data: Data, maxBytes: Int?, index: Int) -> DraftPhoto? {
        guard let image = UIImage(data: data) else { return nil }
        let limit = max(200_000, (maxBytes ?? fallbackMaxBytes) - 64 * 1024)
        for (side, quality) in [(2048.0, 0.8), (1600.0, 0.7), (1200.0, 0.6), (900.0, 0.5)] {
            let scaled = image.scaledToFit(longSide: side)
            guard let jpeg = scaled.jpegData(compressionQuality: quality) else { continue }
            if jpeg.count <= limit {
                let thumb = image.scaledToFit(longSide: 240).jpegData(compressionQuality: 0.7) ?? Data()
                let attachment = ChatAttachment.jpeg(jpeg, fileName: "photo-\(index + 1).jpg",
                                                     width: Int(scaled.size.width * scaled.scale),
                                                     height: Int(scaled.size.height * scaled.scale))
                return DraftPhoto(attachment: attachment, thumbnail: thumb)
            }
        }
        return nil
    }
}

private extension UIImage {
    func scaledToFit(longSide: CGFloat) -> UIImage {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let longest = max(pixels.width, pixels.height)
        guard longest > longSide else {
            // Redraw anyway so the orientation is baked in.
            return redrawn(to: pixels)
        }
        let factor = longSide / longest
        return redrawn(to: CGSize(width: (pixels.width * factor).rounded(), height: (pixels.height * factor).rounded()))
    }

    func redrawn(to target: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
