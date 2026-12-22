import AVFoundation
import Foundation
import Observation
import Speech
import InhoBotCore

/// Live, on-device dictation into the composer.
///
/// - iOS 26+: `SpeechAnalyzer` with volatile (partial) results, always on-device
///   (the language model downloads once via `AssetInventory`). `SpeechTranscriber`
///   where the device supports it, otherwise `DictationTranscriber` (same new API,
///   wider device support). The old engine is used only below iOS 26.
/// - iOS 18-25: `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`
///   and partial results. If on-device recognition is not supported for the
///   locale we refuse rather than send audio to a server.
///
/// No audio is recorded to disk or sent anywhere; only text reaches the draft.
@MainActor
@Observable
final class DictationController {
    enum State: Equatable {
        case idle
        case preparing
        case listening
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Finalized + current partial transcript for this dictation session.
    private(set) var transcript = ""

    @ObservationIgnored private var engine: (any DictationEngine)?

    var isActive: Bool { state == .preparing || state == .listening }

    /// `vocabulary`: names and words the speech model should expect.
    func start(locale: Locale = .current, vocabulary: [String] = [], onUpdate: @escaping @MainActor @Sendable (String) -> Void) async {
        guard !isActive else { return }
        state = .preparing
        transcript = ""

        guard await Self.requestPermissions() else {
            state = .failed("Allow Microphone and Speech Recognition in Settings to dictate.")
            return
        }

        let engine: any DictationEngine
        if #available(iOS 26.0, *) {
            engine = AnalyzerDictationEngine(model: SpeechTranscriber.isAvailable ? .speech : .dictation)
        } else {
            engine = LegacyDictationEngine()
        }
        self.engine = engine
        do {
            try await engine.start(locale: locale, vocabulary: vocabulary) { [weak self] text in
                guard let self, self.isActive else { return }
                self.transcript = text
                self.state = .listening
                onUpdate(text)
            }
            if state == .preparing { state = .listening }
        } catch {
            await engine.stop()
            self.engine = nil
            state = .failed(error.localizedDescription)
        }
    }

    func stop() async {
        guard let engine else {
            if case .failed = state { return }
            state = .idle
            return
        }
        self.engine = nil
        await engine.stop()
        state = .idle
    }

    private static func requestPermissions() async -> Bool {
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard microphone else { return false }
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        return speech == .authorized
    }
}

enum DictationError: LocalizedError {
    case unsupportedLocale
    case onDeviceUnavailable
    case audioFormat
    case recognizerUnavailable
    case noMicrophone

    var errorDescription: String? {
        switch self {
        case .unsupportedLocale: return "Dictation does not support this language on device."
        case .onDeviceUnavailable: return "On-device dictation is not available for this language."
        case .audioFormat: return "Could not read the microphone."
        case .recognizerUnavailable: return "Speech recognition is not available right now."
        case .noMicrophone: return "No microphone is available, so dictation can't start."
        }
    }
}

@MainActor
protocol DictationEngine: AnyObject {
    /// `onText` receives the full transcript so far (final + partial).
    func start(locale: Locale, vocabulary: [String], onText: @escaping @MainActor @Sendable (String) -> Void) async throws
    func stop() async
}

private enum AudioSessionHelper {
    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The input format to tap, or `noMicrophone`. Never install a tap on a 0 Hz / 0 channel
    /// format: AVAudioEngine raises an Objective-C exception and the app aborts.
    @MainActor
    static func usableInputFormat(_ engine: AVAudioEngine) throws -> AVAudioFormat {
        let available = AVAudioSession.sharedInstance().isInputAvailable
        guard available else { throw DictationError.noMicrophone }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard AudioInputCheck.isUsable(sampleRate: format.sampleRate, channelCount: format.channelCount) else {
            throw DictationError.noMicrophone
        }
        return format
    }
}

// MARK: - iOS 26+: SpeechAnalyzer

@available(iOS 26.0, *)
@MainActor
final class AnalyzerDictationEngine: DictationEngine {
    enum Model { case speech, dictation }
    private let model: Model
    init(model: Model) { self.model = model }
    private let audioEngine = AVAudioEngine()
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var tapInstalled = false

    func start(locale: Locale, vocabulary: [String], onText: @escaping @MainActor @Sendable (String) -> Void) async throws {
        // Check the microphone before downloading models or starting anything.
        try AudioSessionHelper.activate()
        let inputFormat: AVAudioFormat
        do {
            inputFormat = try AudioSessionHelper.usableInputFormat(audioEngine)
        } catch {
            AudioSessionHelper.deactivate()
            throw error
        }

        let module: any SpeechModule
        let results: AsyncThrowingStream<(text: String, isFinal: Bool), Error>
        switch model {
        case .speech:
            guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                throw DictationError.unsupportedLocale
            }
            // fastResults: words show sooner while the owner talks (V2).
            let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [],
                                                reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            module = transcriber
            results = Self.texts(transcriber.results.map { (String($0.text.characters), $0.isFinal) })
        case .dictation:
            guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
                throw DictationError.unsupportedLocale
            }
            let transcriber = DictationTranscriber(locale: supported, contentHints: [], transcriptionOptions: [.punctuation],
                                                   reportingOptions: [.volatileResults], attributeOptions: [])
            module = transcriber
            results = Self.texts(transcriber.results.map { (String($0.text.characters), $0.isFinal) })
        }
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await installation.downloadAndInstall()
        }
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw DictationError.audioFormat
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        self.analyzer = analyzer
        if !vocabulary.isEmpty {
            // Their names and words (Touches, NBTX, OpenClaw…), so they aren't misheard (V2).
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(context)
        }

        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        inputContinuation = continuation

        resultsTask = Task { @MainActor in
            var finalized = ""
            do {
                for try await result in results {
                    if result.isFinal {
                        finalized += result.text
                        onText(finalized)
                    } else {
                        onText(finalized + result.text)
                    }
                }
            } catch {
                // Stream ends on stop or error; the draft keeps what was heard.
            }
        }

        let input = audioEngine.inputNode
        let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat)
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: Self.makeTap(converter: converter, format: analyzerFormat, continuation: continuation))
        tapInstalled = true
        audioEngine.prepare()
        try audioEngine.start()
        try await analyzer.start(inputSequence: inputs)
    }

    func stop() async {
        if audioEngine.isRunning { audioEngine.stop() }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }
        analyzer = nil
        await resultsTask?.value
        resultsTask = nil
        AudioSessionHelper.deactivate()
    }

    nonisolated private static func texts<S: AsyncSequence & Sendable>(_ sequence: S) -> AsyncThrowingStream<(text: String, isFinal: Bool), Error>
    where S.Element == (String, Bool) {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await (text, isFinal) in sequence { continuation.yield((text: text, isFinal: isFinal)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Built outside the main actor: the tap runs on the realtime audio thread.
    nonisolated private static func makeTap(
        converter: AVAudioConverter?,
        format: AVAudioFormat,
        continuation: AsyncStream<AnalyzerInput>.Continuation
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let converted = convert(buffer, using: converter, to: format) else { return }
            continuation.yield(AnalyzerInput(buffer: converted))
        }
    }

    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter?, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        guard let converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : output
    }
}

// MARK: - iOS 18-25: SFSpeechRecognizer (on-device only)

@MainActor
final class LegacyDictationEngine: DictationEngine {
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false

    func start(locale: Locale, vocabulary: [String], onText: @escaping @MainActor @Sendable (String) -> Void) async throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            throw DictationError.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw DictationError.onDeviceUnavailable
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.contextualStrings = vocabulary
        self.request = request

        try AudioSessionHelper.activate()
        let format: AVAudioFormat
        do {
            format = try AudioSessionHelper.usableInputFormat(audioEngine)
        } catch {
            AudioSessionHelper.deactivate()
            throw error
        }
        let input = audioEngine.inputNode
        input.installTap(onBus: 0, bufferSize: 2048, format: format, block: Self.makeTap(request: request))
        tapInstalled = true
        audioEngine.prepare()
        try audioEngine.start()

        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeResultHandler(onText: onText))
    }

    /// Built outside the main actor: called on the audio thread.
    nonisolated private static func makeTap(request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    /// Built outside the main actor: called on a recognizer queue.
    nonisolated private static func makeResultHandler(
        onText: @escaping @MainActor @Sendable (String) -> Void
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            Task { @MainActor in onText(text) }
        }
    }

    func stop() async {
        if audioEngine.isRunning { audioEngine.stop() }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        task?.finish()
        task = nil
        request = nil
        AudioSessionHelper.deactivate()
    }
}
