import InhoBotCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Text field + live dictation + photos + send (or Stop while the agent is
/// replying). Dictated words stream into the same editable field; typing
/// while dictating stops dictation so edits are kept, and Tidy up cleans what
/// was said (see `VoiceTyping`). When replying to a message, quick answers sit
/// above the field.
struct ComposerView: View {
    @Bindable var model: ChatViewModel
    let voice: VoiceTyping
    var focused: FocusState<Bool>.Binding

    @State private var pickedItems: [PhotosPickerItem] = []
    /// A copied picture is waiting on the clipboard. Checking `hasImages` doesn't read it, so no paste prompt; the
    /// system Paste button reads it on their tap.
    @State private var clipboardHasPicture = false
    @State private var pastedChangeCount = -1

    private var draftIsEmpty: Bool {
        model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.photos.isEmpty
    }

    var body: some View {
        VStack(spacing: 6) {
            if let reply = model.replyingTo {
                replyBar(reply)
            }
            if let card = model.aboutCard {
                cardBar(card)
            }
            if !model.photos.isEmpty || model.isPreparingPhotos {
                photoStrip
            }
            if let notice = model.composerNotice {
                Text(notice).font(.caption).foregroundStyle(.red)
            } else {
                VoiceStatusLine(voice: voice, text: $model.draft)
            }
            HStack(alignment: .bottom, spacing: 6) {
                PhotosPicker(selection: $pickedItems, maxSelectionCount: max(1, 4 - model.photos.count), matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3)
                        .frame(width: 32, height: 36)
                }
                .disabled(model.photos.count >= 4)
                .accessibilityLabel("Add a photo")

                if clipboardHasPicture && model.photos.count < 4 {
                    PasteButton(supportedContentTypes: [.image]) { providers in
                        pastedChangeCount = UIPasteboard.general.changeCount
                        Task { await pasteImages(providers) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .tint(.blue)
                    .frame(height: 36)
                    .accessibilityLabel("Paste the copied picture")
                }

                MicButton(voice: voice, text: $model.draft)

                TextField(placeholder, text: $model.draft, axis: .vertical)
                    .lineLimit(1...8)
                    .focused(focused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                if model.isWorking && draftIsEmpty {
                    Button {
                        Task { await model.stop() }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.red)
                    }
                    .accessibilityLabel("Stop \(model.item.displayName)")
                } else {
                    Button {
                        Task {
                            await voice.reset()
                            await model.send()
                        }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                    }
                    .disabled(!model.canSend)
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .onChange(of: model.draft) { _, newValue in
            voice.textChanged(newValue)    // their typing stops the mic and keeps their edit
        }
        .onAppear(perform: checkClipboard)
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in checkClipboard() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in checkClipboard() }
        .onChange(of: pastedChangeCount) { _, _ in checkClipboard() }
        .onChange(of: pickedItems) { _, items in
            guard !items.isEmpty else { return }
            pickedItems = []
            Task {
                var datas: [Data] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) { datas.append(data) }
                }
                await model.addPhotos(datas)
            }
        }
    }

    private func checkClipboard() {
        let board = UIPasteboard.general
        clipboardHasPicture = board.hasImages && board.changeCount != pastedChangeCount
    }

    private func pasteImages(_ providers: [NSItemProvider]) async {
        var datas: [Data] = []
        for provider in providers.prefix(max(0, 4 - model.photos.count)) {
            let data: Data? = await withCheckedContinuation { done in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in done.resume(returning: data) }
            }
            if let data { datas.append(data) }
        }
        if !datas.isEmpty { await model.addPhotos(datas) }
    }

    private var placeholder: String {
        if model.aboutCard != nil { return "Your question or note" }
        return model.replyingTo == nil ? "Message \(model.item.displayName)" : "Your reply"
    }

    /// The Feed card their note goes with.
    private func cardBar(_ card: CardReference) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule().fill(Color.accentColor).frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("About this Feed card").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                Text(card.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button {
                model.aboutCard = nil
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .accessibilityLabel("Remove the card")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func replyBar(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Capsule().fill(Color.accentColor).frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Replying to \(model.item.displayName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(message.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Button {
                    model.replyingTo = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Cancel reply")
            }
            .fixedSize(horizontal: false, vertical: true)
            if draftIsEmpty {
                HStack(spacing: 8) {
                    ForEach(ChatViewModel.quickReplies, id: \.self) { answer in
                        Button(answer) {
                            Task { await model.sendQuickReply(answer) }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var photoStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.photos) { photo in
                    ZStack(alignment: .topTrailing) {
                        if let image = UIImage(data: photo.thumbnail) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        Button {
                            model.removePhoto(photo)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .offset(x: 4, y: -4)
                        .accessibilityLabel("Remove photo")
                    }
                }
                if model.isPreparingPhotos {
                    ProgressView().frame(width: 56, height: 56)
                }
            }
            .padding(.top, 4)
        }
    }
}
