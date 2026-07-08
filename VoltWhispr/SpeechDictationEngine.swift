import Foundation
import AVFoundation
import Speech

protocol SpeechDictating: Sendable {
    func requestPermissions() async -> Bool
    func startRecording() throws
    /// Ends capture and returns the final transcript (or the best partial).
    func finishRecording() async -> String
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
    }

    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestTranscript = ""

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

        latestTranscript = ""
        didResolve = false
        finalizeTimeoutTask?.cancel()
        finalizeTimeoutTask = nil

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true   // enforce: audio stays local
        self.request = request

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        // The tap block runs on CoreAudio's real-time render thread, so it must
        // be @Sendable (non-isolated): inside this @MainActor type a plain
        // closure inherits main-actor isolation, and Swift 6's runtime isolation
        // check would trap when the audio engine invokes it off the main thread.
        // `request` is captured via a nonisolated(unsafe) local because
        // SFSpeechAudioBufferRecognitionRequest isn't Sendable; appending buffers
        // to it from the audio callback is Apple's documented pattern.
        nonisolated(unsafe) let tapRequest = request
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            tapRequest.append(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()

        // @Sendable: the recognizer invokes this handler on a background queue.
        // Without it, the closure inherits this @MainActor type's isolation and
        // Swift 6 traps at runtime when called off-main. All main-actor state
        // access is hopped via the inner `Task { @MainActor in }`.
        recognitionTask = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            guard let self else { return }
            // Extract Sendable values on the recognizer's queue; only String/Bool
            // cross to the main actor (SFSpeechRecognitionResult isn't Sendable).
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let hadError = error != nil
            Task { @MainActor in
                if let transcript {
                    self.latestTranscript = transcript
                    if isFinal { self.resolveFinal(with: self.latestTranscript) }
                }
                if hadError { self.resolveFinal(with: self.latestTranscript) }
            }
        }
    }

    func finishRecording() async -> String {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()

        let transcript = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            self.finalContinuation = c
            // Fallback: if no isFinal within 1.5s, resolve with the best partial.
            self.finalizeTimeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                self.resolveFinal(with: self.latestTranscript)
            }
        }

        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        return transcript
    }

    private func resolveFinal(with text: String) {
        guard !didResolve, let c = finalContinuation else { return }
        didResolve = true
        finalContinuation = nil
        finalizeTimeoutTask?.cancel()
        finalizeTimeoutTask = nil
        c.resume(returning: text)
    }
}
