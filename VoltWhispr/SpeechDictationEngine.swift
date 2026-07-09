import Foundation
import AVFoundation
import Speech

protocol SpeechDictating: Sendable {
    func requestPermissions() async -> Bool
    func startRecording() throws
    /// Ends capture and returns the final transcript (or the best partial).
    /// Throws when recognition failed outright and produced no transcript
    /// (e.g. macOS Dictation is disabled), so the failure surfaces as a
    /// visible error state instead of a silent empty result.
    func finishRecording() async throws -> String
}

/// Captures microphone audio and transcribes it entirely on-device via
/// `SFSpeechRecognizer`. Audio never leaves the Mac: `startRecording()`
/// enforces `requiresOnDeviceRecognition` and refuses to start unless the
/// recognizer can guarantee on-device recognition. Never falls back to
/// server-based recognition.
@MainActor
// Conformance clause notes (both required once `SpeechDictating` refines
// `Sendable`; neither was needed before):
//
// - `@preconcurrency SpeechDictating` replaces Task 7's isolated-conformance
//   spelling (`@MainActor SpeechDictating`, SE-0470) for this conformance.
//   That spelling now hits a *hard* compiler error — isolated conformances
//   cannot be formed to a `SendableMetatype`-inheriting protocol (Swift
//   rejects it outright: "cannot form main actor-isolated conformance ...
//   to SendableMetatype-inheriting protocol"), because a conformance that's
//   only usable while known-isolated to MainActor is incompatible with a
//   protocol promising the type is safe to hand to any isolation domain.
//   `@preconcurrency` is what's left of the compiler's original three
//   suggested fixes (`@MainActor` / `nonisolated` / `@preconcurrency`):
//   `nonisolated` is still a dead end (`startRecording()` synchronously
//   touches `@MainActor`-isolated stored state and, being non-`async`,
//   cannot `await`-hop out of that), and `@MainActor` is now the hard error
//   above. `@preconcurrency` still lets `startRecording()` (a synchronous,
//   non-`async` requirement) be satisfied by a `@MainActor`-isolated
//   witness, downgrading the isolation-crossing check to a warning (none
//   surfaces here — see Task 7's `finishRecording()`/`resolveFinal` design
//   plus this type never being handed off pre-hop, below).
// - `@unchecked Sendable`: every stored property is `@MainActor`-isolated,
//   so all of this type's mutable state is confined to the main actor and
//   can only ever be accessed serially from it — the compiler just can't
//   derive that automatically for a plain (non-isolated) conformance.
final class SpeechDictationEngine: @preconcurrency SpeechDictating, @unchecked Sendable {
    enum EngineError: Error {
        case recognizerUnavailable
        case onDeviceUnavailable
        /// macOS refuses on-device recognition while Siri AND Dictation are
        /// both turned off (kLSRErrorDomain #201). The user must enable
        /// Dictation in System Settings → Keyboard.
        case dictationDisabled
        /// Recognition failed outright before producing any transcript.
        case recognitionFailed(String)
    }

    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestTranscript = ""
    /// The recognition task's terminal error for the CURRENT session, if any.
    /// When the session ends with an empty transcript AND this is set, the
    /// failure is surfaced by `finishRecording()` instead of returning "".
    private var recognitionError: Error?

    /// `finishRecording()`'s continuation. Resolved exactly once, by
    /// `resolveFinal(with:)`, which is the single choke point for all three
    /// resolution paths (isFinal result, recognition error, finalize timeout).
    private var finalContinuation: CheckedContinuation<String, Never>?
    private var didResolve = false

    /// The ~1.5s fallback timer armed by `finishRecording()`. Tracked (rather
    /// than fire-and-forget) so it can be cancelled the moment the session it
    /// belongs to resolves. Without this, a timer from a finished session
    /// could still fire ~1.5s later and — since `didResolve`/`finalContinuation`
    /// are reset by the *next* `startRecording()` — incorrectly resolve a
    /// subsequent recording session's `finishRecording()` early with a
    /// truncated transcript if the user starts a new recording within that
    /// window. Cancelling on every resolution path (and defensively on
    /// `startRecording()`) closes that race.
    private var finalizeTimeoutTask: Task<Void, Never>?

    /// Emits a normalized 0...1 microphone input level for each captured audio
    /// buffer, called on the audio render thread. The composition root wires
    /// this to the controller to drive a live waveform, so the user can see
    /// their voice is actually being heard.
    var audioLevelHandler: (@Sendable (Float) -> Void)?

    func requestPermissions() async -> Bool {
        // The authorization completion handlers are invoked by the frameworks on
        // a background queue. They MUST be @Sendable (non-isolated) — otherwise,
        // inside this @MainActor type, they inherit main-actor isolation and
        // Swift 6's runtime isolation check traps (EXC_BREAKPOINT) the moment the
        // framework calls them off the main thread. Resuming a CheckedContinuation
        // (which is Sendable) is safe from any thread.
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in c.resume(returning: status) }
        }
        guard speech == .authorized else { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in c.resume(returning: granted) }
        }
    }

    func startRecording() throws {
        guard let recognizer, recognizer.isAvailable else { throw EngineError.recognizerUnavailable }
        guard recognizer.supportsOnDeviceRecognition else { throw EngineError.onDeviceUnavailable }
        AppLog.trace("engine.startRecording: guards passed (recognizer available + on-device)")

        latestTranscript = ""
        recognitionError = nil
        didResolve = false
        finalizeTimeoutTask?.cancel()
        finalizeTimeoutTask = nil

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true   // enforce: audio stays local
        self.request = request

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        AppLog.trace("engine.startRecording: input format sampleRate=\(format.sampleRate) channels=\(format.channelCount)")
        input.removeTap(onBus: 0)
        // The tap block runs on CoreAudio's real-time render thread, so it must
        // be @Sendable (non-isolated): inside this @MainActor type a plain
        // closure inherits main-actor isolation, and Swift 6's runtime isolation
        // check would trap when the audio engine invokes it off the main thread.
        // `request` is captured via a nonisolated(unsafe) local because
        // SFSpeechAudioBufferRecognitionRequest isn't Sendable; appending buffers
        // to it from the audio callback is Apple's documented pattern.
        nonisolated(unsafe) let tapRequest = request
        let levelHandler = audioLevelHandler
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            tapRequest.append(buffer)
            levelHandler?(rmsLevel(buffer))
        }
        audioEngine.prepare()
        try audioEngine.start()
        AppLog.trace("engine.startRecording: audioEngine started; installing recognitionTask")

        // @Sendable: the recognizer invokes this handler on a background queue.
        // Without it, the closure inherits this @MainActor type's isolation and
        // Swift 6 traps at runtime when called off-main. All main-actor state
        // access is hopped via the inner `Task { @MainActor in }`.
        recognitionTask = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            AppLog.trace("engine.recognitionTask cb: hasResult=\(result != nil) isFinal=\(result?.isFinal ?? false) len=\(result?.bestTranscription.formattedString.count ?? -1) error=\((error as NSError?).map { "\($0.domain) #\($0.code): \($0.localizedDescription)" } ?? "nil")")
            guard let self else { return }
            // Extract Sendable values on the recognizer's queue; only String/Bool
            // cross to the main actor (SFSpeechRecognitionResult isn't Sendable).
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let recognitionError = error   // `any Error` is Sendable; safe to hop
            Task { @MainActor in
                if let transcript {
                    self.latestTranscript = transcript
                    if isFinal { self.resolveFinal(with: self.latestTranscript) }
                }
                if let recognitionError {
                    self.recognitionError = recognitionError
                    self.resolveFinal(with: self.latestTranscript)
                }
            }
        }
    }

    func finishRecording() async throws -> String {
        AppLog.trace("engine.finishRecording: stop audio, endAudio, arm 1.5s fallback")
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()

        let transcript = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            self.finalContinuation = c
            // Fallback: if no isFinal within 1.5s, resolve with the best partial.
            self.finalizeTimeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                AppLog.trace("engine.finishRecording: 1.5s fallback firing")
                self.resolveFinal(with: self.latestTranscript)
            }
        }

        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil

        // No transcript AND the recognizer reported a terminal error: surface
        // the failure instead of silently returning "" (which would read as
        // "nothing heard"). kLSRErrorDomain #201 = "Siri and Dictation are
        // disabled" — recognition can't run until Dictation is enabled.
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, let nsError = recognitionError as NSError? {
            AppLog.trace("engine.finishRecording: throwing (\(nsError.domain) #\(nsError.code): \(nsError.localizedDescription))")
            if nsError.domain == "kLSRErrorDomain" && nsError.code == 201 {
                throw EngineError.dictationDisabled
            }
            throw EngineError.recognitionFailed(nsError.localizedDescription)
        }

        AppLog.trace("engine.finishRecording: returning len=\(transcript.count)")
        return transcript
    }

    private func resolveFinal(with text: String) {
        guard !didResolve, let c = finalContinuation else {
            AppLog.trace("engine.resolveFinal: no-op (didResolve=\(self.didResolve) hasCont=\(self.finalContinuation != nil))")
            return
        }
        AppLog.trace("engine.resolveFinal: resolving len=\(text.count)")
        didResolve = true
        finalContinuation = nil
        finalizeTimeoutTask?.cancel()
        finalizeTimeoutTask = nil
        c.resume(returning: text)
    }
}

/// Normalized 0...1 loudness of a PCM buffer (RMS mapped from ~-50 dBFS...0 dBFS).
/// A free, nonisolated function so it can be called from the render-thread tap
/// closure without crossing into the engine's `@MainActor` isolation.
private func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channel = buffer.floatChannelData?[0] else { return 0 }
    let count = Int(buffer.frameLength)
    guard count > 0 else { return 0 }
    var sumSquares: Float = 0
    for i in 0..<count {
        let sample = channel[i]
        sumSquares += sample * sample
    }
    let rms = (sumSquares / Float(count)).squareRoot()
    let db = 20 * log10f(max(rms, 1e-7))          // ~ -140...0 dBFS
    let clamped = min(0, max(-50, db))            // usable speaking range
    return (clamped + 50) / 50                    // → 0...1
}
