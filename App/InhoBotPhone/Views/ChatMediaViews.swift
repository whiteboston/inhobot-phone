import InhoBotCore
import Photos
import SwiftUI
import UIKit

/// Pictures and files inside a chat bubble. A picture fills the bubble's width with its shape kept and opens full
/// screen on a tap; a file is a row that opens in Quick Look.
struct BubbleMedia: View {
    let media: [ChatMedia]

    @State private var viewing: ViewerStart?
    @State private var preview: URL?
    @State private var opening: String?
    @State private var failedFiles: Set<String> = []

    private struct ViewerStart: Identifiable {
        let id: String
    }

    private var pictures: [ChatMedia] { media.filter(\.isImage) }
    private var files: [ChatMedia] { media.filter { !$0.isImage } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(pictures) { picture in
                BubblePicture(media: picture) { viewing = ViewerStart(id: picture.id) }
            }
            ForEach(files) { file in
                Button { open(file) } label: {
                    BubbleFileRow(media: file, isOpening: opening == file.id, failed: failedFiles.contains(file.id))
                }
                .buttonStyle(.plain)
                .disabled(opening != nil)
            }
        }
        .fullScreenCover(item: $viewing) { start in
            MediaViewer(pictures: pictures, current: start.id)
        }
        .quickLookPreview($preview)
    }

    private func open(_ file: ChatMedia) {
        opening = file.id
        failedFiles.remove(file.id)
        Task {
            do {
                preview = try await ChatMediaStore.shared.file(for: file)
            } catch {
                failedFiles.insert(file.id)
            }
            opening = nil
        }
    }
}

/// One picture at the bubble's width (narrower when it is very tall), loading in place.
private struct BubblePicture: View {
    let media: ChatMedia
    let onOpen: () -> Void

    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    private var ratio: CGFloat {
        let value = image.map { $0.size.width / max($0.size.height, 1) } ?? media.aspectRatio.map { CGFloat($0) } ?? 4 / 3
        return min(max(value, 0.3), 4)
    }

    var body: some View {
        AspectFitLayout(ratio: ratio, maxHeight: 440) {
            ZStack {
                Color(.tertiarySystemFill)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else if failed {
                    VStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.title2)
                        Text("Picture didn't load")
                            .font(.footnote)
                    }
                    .foregroundStyle(.secondary)
                    .padding()
                } else {
                    ProgressView()
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            if failed {
                failed = false
                attempt += 1
            } else if image != nil {
                onOpen()
            }
        }
        .task(id: attempt) {
            guard image == nil else { return }
            do {
                image = try await ChatMediaStore.shared.picture(for: media, maxPixels: 1400)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(media.name ?? "Picture")
        .accessibilityValue(failed ? "Didn't load" : image == nil ? "Loading" : "")
        .accessibilityAddTraits([.isImage, .isButton])
    }
}

/// Takes the offered width and sizes its content to `ratio`, shrinking the width when that would be taller than
/// `maxHeight`, so a picture keeps its shape inside a bubble.
private struct AspectFitLayout: Layout {
    let ratio: CGFloat
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 280
        var width = offered
        var height = width / ratio
        if height > maxHeight {
            height = maxHeight
            width = height * ratio
        }
        return CGSize(width: width.rounded(.down), height: height.rounded(.down))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// A file the agent sent: its kind, name and size.
private struct BubbleFileRow: View {
    let media: ChatMedia
    let isOpening: Bool
    let failed: Bool

    private var symbol: String {
        switch media.kind {
        case .video: return "film"
        case .audio: return "waveform"
        case .document: return media.mimeType == "application/pdf" ? "doc.richtext" : "doc"
        case .image: return "photo"
        }
    }

    private var detail: String {
        if failed { return "Didn't open" }
        let type = (media.fileName as NSString).pathExtension.uppercased()
        let size = media.sizeBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        return [type.isEmpty ? nil : type, size].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(media.fileName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(failed ? Color.red : Color.secondary)
                }
            }
            Spacer(minLength: 0)
            if isOpening { ProgressView() }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(media.fileName)
        .accessibilityValue(detail)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Full screen

/// The pictures of one message full screen: pinch or double tap to zoom, swipe between them, Share or Save.
struct MediaViewer: View {
    let pictures: [ChatMedia]
    @State var current: String

    @Environment(\.dismiss) private var dismiss
    @State private var fileURL: URL?
    @State private var note: String?
    @State private var isSaving = false

    private var currentMedia: ChatMedia? { pictures.first { $0.id == current } }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            // The bar sits above the pictures, not over them: a zoomable picture would take its taps.
            VStack(spacing: 0) {
                topBar
                TabView(selection: $current) {
                    ForEach(pictures) { picture in
                        ViewerPage(media: picture)
                            .tag(picture.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: pictures.count > 1 ? .automatic : .never))
            }

            if let note {
                Text(note)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 48)
                    .transition(.opacity)
            }
        }
        .statusBarHidden()
        .task(id: current) {
            fileURL = nil
            guard let currentMedia else { return }
            fileURL = try? await ChatMediaStore.shared.file(for: currentMedia)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
            Spacer()
            if let fileURL {
                ShareLink(item: fileURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Share")
                Button { save(fileURL) } label: {
                    Group {
                        if isSaving { ProgressView().tint(.white) } else { Image(systemName: "square.and.arrow.down") }
                    }
                    .font(.headline)
                    .frame(width: 44, height: 44)
                }
                .disabled(isSaving)
                .accessibilityLabel("Save to Photos")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 52)
    }

    private func save(_ url: URL) {
        isSaving = true
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if status == .authorized || status == .limited {
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: url, options: nil)
                    }
                    show("Saved to Photos")
                } catch {
                    show("Couldn't save the picture.")
                }
            } else {
                show("Photos access is off for InhoBot.")
            }
            isSaving = false
        }
    }

    private func show(_ text: String) {
        withAnimation { note = text }
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { if note == text { note = nil } }
        }
    }
}

/// One picture, loaded large enough to zoom into.
private struct ViewerPage: View {
    let media: ChatMedia
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                ZoomableImage(image: image)
                    .accessibilityLabel(media.name ?? "Picture")
            } else if failed {
                Text("Picture didn't load.")
                    .foregroundStyle(.white.opacity(0.8))
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            do {
                image = try await ChatMediaStore.shared.picture(for: media, maxPixels: 4096)
            } catch {
                failed = true
            }
        }
    }
}

/// A picture in a scroll view: pinch to zoom (up to 6×), double tap to zoom in or back out, centered when smaller
/// than the screen.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingScrollView {
        let view = ZoomingScrollView()
        view.imageView.image = image
        return view
    }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        if view.imageView.image !== image {
            view.imageView.image = image
            view.zoomScale = 1
            view.setNeedsLayout()
        }
    }
}

final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var laidOutSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 6
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize, let image = imageView.image, image.size.width > 0, image.size.height > 0 else {
            center()
            return
        }
        laidOutSize = bounds.size
        zoomScale = 1
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        let fitted = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        imageView.frame = CGRect(origin: .zero, size: fitted)
        contentSize = fitted
        center()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    private func center() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2)
        let vertical = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let scale: CGFloat = 2.5
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                 animated: true)
        }
    }
}
