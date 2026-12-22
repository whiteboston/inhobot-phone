import Foundation

/// Live (not yet persisted) assistant output for one run.
public struct LiveRun: Sendable, Equatable, Identifiable {
    public enum Phase: Sendable, Equatable {
        /// Run admitted, no text yet (`status` events carry the startup phase).
        case starting(String?)
        case streaming
        case final
        case aborted(String?)
        case failed(String)
    }

    public var id: String { runId }
    public let runId: String
    public let sessionKey: String
    public var text: String
    public var phase: Phase
    public var lastSeq: Int
    /// Earlier notes of this run seen live (a new message replaced the text), oldest first.
    public var steps: [String] = []

    /// The text as the chat shows it: without raw `MEDIA:/path` lines.
    public var shownText: String { ChatMessage.hidingMediaLines(text) }

    public var isTerminal: Bool {
        switch phase {
        case .final, .aborted, .failed: return true
        default: return false
        }
    }

    /// Stopped or failed: the UI keeps these until the user dismisses them or
    /// sends again, because history may not contain what went wrong.
    public var endedAbnormally: Bool {
        switch phase {
        case .aborted, .failed: return true
        default: return false
        }
    }
}

extension LiveRun {
    /// A message snapshot: when it isn't the current text growing, the agent started a new note and the old one
    /// becomes a step.
    mutating func replaceText(with new: String) {
        let old = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !old.isEmpty, !new.hasPrefix(text), !ChatMessage.isSilent(old), steps.last != old {
            steps.append(old)
        }
        text = new
    }
}

/// Folds `chat` events into per-run text (docs/gateway/protocol/rpc-bootstrap-and-events.md):
/// - `delta`: a `message` snapshot is authoritative and already includes
///   `deltaText`; `replace: true` makes `deltaText` the whole text (may be
///   empty); otherwise append `deltaText`.
/// - `final`/`aborted`: a supplied `message` is the complete result.
/// - Run-local `seq` may skip numbers (pacing) but never goes back; drop
///   anything at or below the last applied `seq`.
public struct ChatRunAssembler: Sendable {
    public private(set) var runs: [String: LiveRun] = [:]

    public init() {}

    /// Applies an event. Returns the updated run, or nil if it was ignored.
    @discardableResult
    public mutating func apply(_ event: ChatEvent) -> LiveRun? {
        if event.state == .unknown { return nil }
        var run = runs[event.runId] ?? LiveRun(
            runId: event.runId,
            sessionKey: event.sessionKey,
            text: "",
            phase: .starting(nil),
            lastSeq: -1
        )
        if event.seq <= run.lastSeq { return nil }
        if run.isTerminal { return nil }
        run.lastSeq = event.seq

        switch event.state {
        case .status:
            run.phase = .starting(event.phase)
        case .delta:
            if let snapshot = event.message {
                run.replaceText(with: ChatMessage.extractText(from: snapshot))
            } else if event.replace == true {
                run.text = event.deltaText ?? ""
            } else {
                run.text += event.deltaText ?? ""
            }
            run.phase = .streaming
        case .final:
            if let message = event.message { run.replaceText(with: ChatMessage.extractText(from: message)) }
            run.phase = .final
        case .aborted:
            if let message = event.message { run.text = ChatMessage.extractText(from: message) }
            run.phase = .aborted(event.errorMessage ?? event.stopReason)
        case .error:
            run.phase = .failed(event.errorMessage ?? event.errorKind ?? "The run failed.")
        case .unknown:
            return nil
        }
        runs[event.runId] = run
        return run
    }

    /// Seeds a run from `chat.history.inFlightRun` after (re)connect.
    public mutating func adopt(_ inFlight: InFlightRun, sessionKey: String) {
        guard runs[inFlight.runId] == nil else { return }
        runs[inFlight.runId] = LiveRun(
            runId: inFlight.runId,
            sessionKey: sessionKey,
            text: inFlight.text ?? "",
            phase: .streaming,
            lastSeq: -1
        )
    }

    public mutating func remove(runId: String) {
        runs[runId] = nil
    }

    public mutating func removeAll() {
        runs.removeAll()
    }

    public func runs(forSession sessionKey: String) -> [LiveRun] {
        runs.values.filter { $0.sessionKey == sessionKey }.sorted { $0.runId < $1.runId }
    }
}
