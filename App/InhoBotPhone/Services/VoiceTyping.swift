import Foundation
import FoundationModels
import Observation
import SwiftUI

/// Voice typing for any text box: the words stream into the box as the owner talks, typing stops the mic and keeps their edit,
/// and once the owner stops talking "Tidy up" can clean the spoken text on the iPhone itself, with Undo. The chat box and
/// Send back both use it.
@MainActor
@Observable
final class VoiceTyping {
    enum Tidy: Equatable {
        case none
        /// Dictated text is in the box and can be tidied.
        case available
        case working
        /// Tidied; Undo puts `original` back.
        case done(original: String)
        case failed(String)
    }

    let dictation = DictationController()
    private(set) var tidy: Tidy = .none

    /// Text in the box before the mic started; what the owner says is added after it.
    @ObservationIgnored private var base = ""
    /// The last text the mic wrote, to tell its writes from their typing.
    @ObservationIgnored private var lastWritten: String?
    @ObservationIgnored private var tidiedText: String?

    var isActive: Bool { dictation.isActive }

    /// Starts or stops the mic for `text`.
    func toggle(_ text: Binding<String>) async {
        if dictation.isActive {
            await stop()
            return
        }
        let current = text.wrappedValue
        base = current.isEmpty || current.hasSuffix(" ") || current.hasSuffix("\n") ? current : current + " "
        lastWritten = current
        tidy = .none
        await dictation.start(vocabulary: VoiceVocabulary.words) { [weak self] transcript in
            guard let self else { return }
            let heard = transcript.trimmingCharacters(in: .whitespaces)
            let written = self.base + Self.capitalizedStart(heard, after: self.base)
            self.lastWritten = written
            text.wrappedValue = written
        }
    }

    /// Stops the mic and offers Tidy up when it heard something.
    func stop() async {
        let heardSomething = lastWritten.map { $0 != base && !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? false
        await dictation.stop()
        lastWritten = nil
        if heardSomething, DictationTidier.isAvailable { tidy = .available }
    }

    /// Call from `onChange` of the text: their own typing stops the mic and keeps their edit; after a tidy, an edit drops
    /// the Undo.
    func textChanged(_ newValue: String) {
        if dictation.isActive, let last = lastWritten, newValue != last {
            lastWritten = nil
            Task { await self.stop() }
        }
        if case .done = tidy, newValue != tidiedText { tidy = .none }
    }

    /// The text was sent or the box closed.
    func reset() async {
        await dictation.stop()
        lastWritten = nil
        tidy = .none
    }

    func tidyUp(_ text: Binding<String>) async {
        let original = text.wrappedValue
        guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        tidy = .working
        do {
            let cleaned = try await DictationTidier.tidy(original)
            // The owner typed while it worked: keep their text.
            guard text.wrappedValue == original else { tidy = .none; return }
            text.wrappedValue = cleaned
            tidiedText = cleaned
            tidy = .done(original: original)
        } catch {
            tidy = .failed("Couldn't tidy it up on this iPhone just now.")
        }
    }

    func undoTidy(_ text: Binding<String>) {
        guard case .done(let original) = tidy else { return }
        text.wrappedValue = original
        tidy = .available
    }

    /// The first spoken word of a new sentence starts with a capital.
    static func capitalizedStart(_ heard: String, after base: String) -> String {
        let before = base.trimmingCharacters(in: .whitespaces)
        let newSentence = before.isEmpty || before.hasSuffix(".") || before.hasSuffix("?") || before.hasSuffix("!") || before.hasSuffix("\n")
        guard newSentence, let first = heard.first, first.isLowercase else { return heard }
        return first.uppercased() + heard.dropFirst()
    }
}

/// Their words the speech model should expect (names it would otherwise mishear).
enum VoiceVocabulary {
    static let words: [String] = [
        // Agents
        "Chief of Staff", "Content", "Tech", "Collab", "Sales", "Books", "Digital PR", "Support", "QA", "Analyst",
        // Brands and sites
        "Touches", "Pitch Planner", "WhiteBoston", "White Boston", "J. Lane", "Lane", "NBTX", "NBTX Guide",
        "Riverside FC", "Sample World",
        // Tools and words the owner uses
        "OpenClaw", "Tailscale", "Claude", "Codex", "Slack", "Sentry", "Supabase", "Stripe", "RevenueCat", "Resend",
        "GitHub", "PR", "PRs", "Feed", "Inbox", "Drop folder", "carousel", "carousels", "newsletter", "Substack",
        "ElevenLabs", "IndexNow", "TikTok", "Instagram", "YouTube", "reel", "reels", "send back", "Jamie",
    ]
}

/// Cleans dictated text with Apple's on-device model: punctuation, capitals, filler words and obvious mishearings,
/// keeping their words and meaning. Nothing leaves the iPhone.
enum DictationTidier {
    struct Unavailable: Error {}

    static var isAvailable: Bool {
        guard #available(iOS 26.0, *) else { return false }
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static func tidy(_ text: String) async throws -> String {
        guard #available(iOS 26.0, *), isAvailable else { throw Unavailable() }
        let session = LanguageModelSession(instructions: """
            You clean up text that someone dictated by voice. Fix punctuation, capital letters and obvious speech \
            recognition mistakes, and remove filler words (um, uh, you know, and "like" used as filler) and words they \
            repeated by accident. Keep their words, meaning, order and tone. Do not add, answer, summarize or explain \
            anything. Reply with the cleaned text only.
            Names they use: \(VoiceVocabulary.words.joined(separator: ", ")).
            """)
        let response = try await session.respond(to: text, options: GenerationOptions(temperature: 0))
        let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
        // A reply far longer or shorter than what the owner said is not a tidy-up: keep theirs.
        guard !cleaned.isEmpty, cleaned.count <= text.count * 3 / 2 + 20, cleaned.count >= text.count / 3 else {
            throw Unavailable()
        }
        return cleaned
    }
}

/// The mic button for a text box.
struct MicButton: View {
    let voice: VoiceTyping
    let text: Binding<String>
    var size: Font = .title3

    var body: some View {
        Button {
            Task { await voice.toggle(text) }
        } label: {
            Image(systemName: voice.isActive ? "mic.fill" : "mic")
                .font(size)
                .foregroundStyle(voice.isActive ? Color.red : Color.accentColor)
                .symbolEffect(.pulse, isActive: voice.dictation.state == .listening)
                .frame(width: 32, height: 36)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(voice.isActive ? "Stop dictation" : "Start dictation")
        .sensoryFeedback(.impact(weight: .light), trigger: voice.isActive)
    }
}

/// "Listening…", a mic problem, or Tidy up / Undo under or above a text box. Empty when there's nothing to say.
struct VoiceStatusLine: View {
    let voice: VoiceTyping
    let text: Binding<String>

    var body: some View {
        if case .failed(let message) = voice.dictation.state {
            Text(message).font(.caption).foregroundStyle(.red)
        } else if voice.isActive {
            Label(voice.dictation.state == .preparing ? "Starting dictation…" : "Listening… tap the mic when you're done",
                  systemImage: "waveform")
                .font(.caption)
                .foregroundStyle(.secondary)
                .symbolEffect(.variableColor.iterative, isActive: voice.dictation.state == .listening)
        } else {
            switch voice.tidy {
            case .none:
                EmptyView()
            case .available:
                Button {
                    Task { await voice.tidyUp(text) }
                } label: {
                    Label("Tidy up", systemImage: "wand.and.sparkles")
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            case .working:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Tidying up…").font(.caption).foregroundStyle(.secondary)
                }
            case .done:
                HStack(spacing: 8) {
                    Label("Tidied up", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                    Button("Undo") { voice.undoTidy(text) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                }
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
