import Foundation
import AVFoundation
import Speech

protocol SpeechDictating: Sendable {
    func requestPermissions() async -> Bool
    func startRecording() throws
    /// Ends capture and returns the final transcript (or the best partial).
    /// Throws when recognition failed outright and produced no transcript
    /// (e.g. on-device recognition is unavailable), so the failure surfaces
    /// as a visible error state instead of a silent empty result.
    func finishRecording() async throws -> String
}

/// On-device dictation via macOS 26 SpeechAnalyzer/SpeechTranscriber. Audio
/// never leaves the Mac. Defines and conforms to the `SpeechDictating` seam
/// the app depends on, so the controller/pill/tests are unchanged.
///
/// Conformance clause mirrors the legacy `SpeechDictationEngine` this type
/// replaced: `SpeechDictating` refines `Sendable`, so a `@MainActor` witness
/// needs `@preconcurrency` (isolated conformance to a `SendableMetatype`-
/// inheriting protocol is a hard error) plus `@unchecked Sendable` (all
/// stored state is main-actor-confined, which the compiler can't derive for
/// a plain conformance).
@MainActor
final class SpeechTranscriberEngine: @preconcurrency SpeechDictating, @unchecked Sendable {
    enum EngineError: Error {
        case notAvailable
        case notReady
        case localeUnsupported
        case modelDownloadFailed(String)
        case recognitionFailed(String)
    }

    private let audioEngine = AVAudioEngine()
    private let locale = Locale(identifier: "en-US")
    private let provisioner: SpeechModelProvisioner
    private let vocabulary: () -> [String]
    private let converter = BufferConverter()

    /// Created fresh in `startRecording()` and cleared in `finishRecording()`.
    /// A `SpeechModule`'s `results` stream is single-session; reusing one
    /// across start/finish cycles traps the framework on the next session, so
    /// `prepare()` must never store one here — it only provisions the model
    /// and caches `analyzerFormat` (a property of locale/model, not of the
    /// transcriber instance).
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var analyzerFormat: AVAudioFormat?
    /// Set once `prepare()` has provisioned the model and cached
    /// `analyzerFormat`. `startRecording()` gates readiness on this (not on
    /// `transcriber`, which is now per-session and nil between recordings).
    private var isPrepared = false
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    /// The analyzer-start Task, tracked (not fire-and-forget) so `finishRecording()`
    /// can `await` it and guarantee analysis actually started before it finalizes.
    /// Finalizing before `start(inputSequence:)` has run leaves `results`
    /// non-terminating on a short utterance.
    private var startTask: Task<Void, Never>?
    private var latestTranscript = ""
    /// The current session's terminal recognition error, if any — set from the
    /// results-loop `catch`, the analyzer-start `catch`, or a finalize failure.
    /// When the session ends with an empty transcript AND this is set,
    /// `finishRecording()` throws `recognitionFailed` instead of returning "",
    /// honoring the `SpeechDictating` throw-on-total-failure contract.
    private var recognitionError: Error?

    /// Emits a normalized 0...1 microphone input level for each captured audio
    /// buffer, called on the audio render thread. The composition root wires
    /// this to the controller to drive the live waveform pill.
    var audioLevelHandler: (@Sendable (Float) -> Void)?

    init(provisioner: SpeechModelProvisioner = SpeechModelProvisioner(),
         vocabulary: @escaping () -> [String] = { [] }) {
        self.provisioner = provisioner
        self.vocabulary = vocabulary
    }

    func requestPermissions() async -> Bool {
        // Completion handlers fire on a framework background queue, so they must
        // be @Sendable — inside this @MainActor type a plain closure inherits
        // main-actor isolation and Swift 6's runtime check traps when called
        // off-main. Resuming a CheckedContinuation is safe from any thread.
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable s in c.resume(returning: s) }
        }
        guard speech == .authorized else { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable g in c.resume(returning: g) }
        }
    }

    /// Provision the model and cache the analyzer format. Call once at launch
    /// (from the composition root) so the first `startRecording()` is fast.
    func prepare() async throws {
        guard SpeechTranscriber.isAvailable else { throw EngineError.notAvailable }
        let supported = await SpeechTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) else {
            throw EngineError.localeUnsupported
        }
        // Local probe only — never stored. Provisioning and the analyzer
        // format are properties of the locale/model, not this instance, so a
        // transcriber created fresh later in startRecording() yields the
        // same format without needing to keep this one alive.
        let probe = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        do { try await provisioner.ensureInstalled(for: [probe]) }
        catch { throw EngineError.modelDownloadFailed(String(describing: error)) }
        self.analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])
        isPrepared = true
        AppLog.trace("SpeechTranscriberEngine.prepare: format=\(String(describing: self.analyzerFormat))")
    }

    func startRecording() throws {
        latestTranscript = ""
        recognitionError = nil
        startTask?.cancel()
        startTask = nil
        guard isPrepared, let analyzerFormat else {
            // prepare() hasn't completed yet; kick it and fail this attempt clearly.
            Task { try? await prepare() }
            throw EngineError.notReady
        }

        // Vocabulary → contextual strings.
        let context = AnalysisContext()
        let terms = vocabulary()
        if !terms.isEmpty { context.contextualStrings = [.general: terms] }

        // Audio → AnalyzerInput stream.
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.inputContinuation = continuation

        // Fresh transcriber every session — see the `transcriber` property's
        // doc comment for why this can't be reused across sessions.
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        self.transcriber = transcriber

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        let input = audioEngine.inputNode
        let tapFormat = input.outputFormat(forBus: 0)
        AppLog.trace("SpeechTranscriberEngine.start: tap sampleRate=\(tapFormat.sampleRate)")
        input.removeTap(onBus: 0)
        // The tap runs on CoreAudio's render thread, so the block is @Sendable.
        // `converter` (a non-Sendable class) is captured via nonisolated(unsafe);
        // CoreAudio serializes tap callbacks per bus, so the single-threaded
        // access is safe. `outFormat` is an AVAudioFormat (NS_SWIFT_SENDABLE) so
        // it captures without ceremony.
        nonisolated(unsafe) let converter = self.converter
        let cont = continuation
        let outFormat = analyzerFormat
        let levelHandler = audioLevelHandler
        input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { @Sendable buffer, _ in
            levelHandler?(rmsLevel(buffer))
            if let converted = try? converter.convert(buffer, to: outFormat) {
                cont.yield(AnalyzerInput(buffer: converted))
            }
        }
        audioEngine.prepare()
        try audioEngine.start()

        // Consume results. This Task inherits @MainActor; state mutation is
        // hopped through MainActor.run so it reads clearly regardless.
        let t = transcriber
        resultsTask = Task { [weak self] in
            do {
                for try await result in t.results {
                    let text = String(result.text.characters)
                    let isFinal = result.isFinal
                    await MainActor.run {
                        guard let self else { return }
                        if isFinal {
                            self.latestTranscript += (self.latestTranscript.isEmpty ? "" : " ") + text
                        }
                    }
                }
            } catch {
                AppLog.trace("SpeechTranscriberEngine results error: \(String(describing: error))")
                self?.recognitionError = error
            }
        }

        // Apply vocabulary context, then start analysis. Tracked (not
        // fire-and-forget) so `finishRecording()` can `await startTask?.value`
        // before finalizing — otherwise a finalize-before-start race on a short
        // utterance leaves `results` non-terminating. This Task inherits
        // @MainActor, so `self?.recognitionError` is a serial main-actor write.
        // `start(inputSequence:)` returns promptly (it kicks off analysis; it
        // does not block until end-of-input), so awaiting the task is bounded.
        startTask = Task { [weak self] in
            do {
                if !terms.isEmpty { try await analyzer.setContext(context) }
                try await analyzer.start(inputSequence: stream)
            } catch {
                AppLog.trace("SpeechTranscriberEngine analyzer start error: \(String(describing: error))")
                self?.recognitionError = error
            }
        }
    }

    /// Resumes a continuation at most once. `@MainActor`-isolated (hence implicitly
    /// Sendable), so the two racing tasks below resolve it serially and idempotently.
    @MainActor
    private final class OnceResolver {
        private var cont: CheckedContinuation<Void, Never>?
        init(_ cont: CheckedContinuation<Void, Never>) { self.cont = cont }
        func resolve() { cont?.resume(); cont = nil }
    }

    /// Awaits `task`, but gives up after `timeoutNanos` so a stuck framework task
    /// can never freeze `finishRecording()`. The task is NOT awaited to completion
    /// (that is the whole point) — the caller cancels it separately. Mirrors the
    /// legacy engine's fallback-timer approach.
    private func awaitBounded(_ task: Task<Void, Never>?, timeoutNanos: UInt64) async {
        guard let task else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let resolver = OnceResolver(cont)
            Task { @MainActor in await task.value; resolver.resolve() }
            Task { @MainActor in try? await Task.sleep(nanoseconds: timeoutNanos); resolver.resolve() }
        }
    }

    func finishRecording() async throws -> String {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        inputContinuation?.finish()
        inputContinuation = nil

        // Ensure start ran before finalizing (ordering), but bounded — and cancel
        // the orphan if it overran, so it can't run concurrently with finalize.
        await awaitBounded(startTask, timeoutNanos: 2_000_000_000)
        startTask?.cancel()
        startTask = nil

        // Finalize is itself a framework await; bound it so it can't freeze stop.
        let finalizeTask = Task { @MainActor [weak self] in
            do { try await self?.analyzer?.finalizeAndFinishThroughEndOfInput() }
            catch {
                AppLog.trace("finalize error: \(String(describing: error))")
                self?.recognitionError = error
            }
        }
        await awaitBounded(finalizeTask, timeoutNanos: 2_000_000_000)
        finalizeTask.cancel()

        // Bounded drain of the results task; never structurally await it.
        await awaitBounded(resultsTask, timeoutNanos: 2_000_000_000)
        resultsTask?.cancel()
        resultsTask = nil
        analyzer = nil
        transcriber = nil

        // Fix 3 — throw-on-total-failure contract (SpeechDictating): an empty
        // transcript together with a captured error means recognition failed
        // outright, so surface it as a visible error instead of a silent "".
        let transcript = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if transcript.isEmpty, let error = recognitionError {
            AppLog.trace("SpeechTranscriberEngine.finish: throwing recognitionFailed \(String(describing: error))")
            throw EngineError.recognitionFailed(String(describing: error))
        }
        AppLog.trace("SpeechTranscriberEngine.finish: len=\(transcript.count)")
        return transcript
    }
}

/// Normalized 0...1 loudness of a PCM buffer (RMS mapped from ~-50 dBFS...0).
/// File-private here so the render-thread tap can compute levels without
/// crossing into the engine's @MainActor isolation. The legacy engine has its
/// own file-private copy until Task 6 deletes it — two file-private copies do
/// not clash.
private func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channel = buffer.floatChannelData?[0] else { return 0 }
    let count = Int(buffer.frameLength)
    guard count > 0 else { return 0 }
    var sumSquares: Float = 0
    for i in 0..<count { sumSquares += channel[i] * channel[i] }
    let rms = (sumSquares / Float(count)).squareRoot()
    let db = 20 * log10f(max(rms, 1e-7))
    let clamped = min(0, max(-50, db))
    return (clamped + 50) / 50
}
