import Foundation
import AVFoundation
import Speech
import AudioToolbox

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
/// `SpeechDictating` refines `Sendable`, so a `@MainActor` witness needs
/// `@preconcurrency` (isolated conformance to a `SendableMetatype`-inheriting
/// protocol is a hard error) plus `@unchecked Sendable` (all stored state is
/// main-actor-confined, which the compiler can't derive for a plain
/// conformance).
@MainActor
final class SpeechTranscriberEngine: @preconcurrency SpeechDictating, @unchecked Sendable {
    enum EngineError: Error {
        case notAvailable
        case notReady
        case localeUnsupported
        case modelDownloadFailed(String)
        case recognitionFailed(String)
    }

    /// Recreated fresh in each `startRecording()` — the input unit's capture
    /// device can only be changed while the unit is uninitialized, and it stays
    /// initialized after the first recording, so one shared engine can't switch
    /// mics safely (see the note in `startRecording()`).
    private var audioEngine = AVAudioEngine()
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

    /// Resolves the Core Audio input device UID to capture from, or nil for
    /// the system default. The composition root wires this to
    /// `AppSettings.selectedInputDeviceUID`. Read fresh at the top of every
    /// `startRecording()` call (not cached) so a settings change takes effect
    /// on the next dictation without restarting the app.
    var inputDeviceUID: () -> String? = { nil }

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

        // Start each session from a FRESH engine. `kAudioOutputUnitProperty_
        // CurrentDevice` can only be set on an *uninitialized* input unit, and
        // the unit stays initialized after the first recording — so reusing one
        // engine makes a mic switch silently capture nothing AND leaves the unit
        // in a corrupt state that crashes on a later switch. A fresh engine has a
        // clean, uninitialized unit that accepts the device change.
        audioEngine = AVAudioEngine()
        let input = audioEngine.inputNode
        // CurrentDevice is sticky, so always set an explicit device — the user's
        // pinned choice, or the live system default when "auto". Skipping the
        // call would leave the unit pinned to a previously-selected device.
        let targetInputDevice: AudioDeviceID? = {
            if let uid = inputDeviceUID(), let id = AudioDeviceManager.deviceID(forUID: uid) { return id }
            return AudioDeviceManager.defaultInputDeviceID()
        }()
        if let targetInputDevice { applyInputDevice(targetInputDevice, to: input) }
        // Prepare AFTER setting the device: this initializes the input unit with
        // the selected device, so the format read below reflects THAT device
        // rather than the previous/default one. Installing the tap with a
        // mismatched format silently delivers zero buffers — the "no mic sound,
        // waveform flat" symptom.
        audioEngine.prepare()
        let rawTapFormat = input.outputFormat(forBus: 0)
        // The engine's post-prepare() format is a snapshot that can be STALE
        // after a device redirect (observed: 44100 Hz reported for every
        // device regardless of its real rate). installTap validates the passed
        // format against the true hardware format and throws an Objective-C
        // NSException ("format.sampleRate == inputHWFormat.sampleRate") on
        // mismatch — so rebuild the format from the device's authoritative
        // nominal rate, queried straight from CoreAudio.
        var tapFormat = rawTapFormat
        if let targetInputDevice,
           let nativeRate = AudioDeviceManager.nominalSampleRate(for: targetInputDevice),
           nativeRate != rawTapFormat.sampleRate,
           let corrected = AVAudioFormat(commonFormat: rawTapFormat.commonFormat, sampleRate: nativeRate,
                                         channels: rawTapFormat.channelCount, interleaved: rawTapFormat.isInterleaved) {
            tapFormat = corrected
        }
        guard tapFormat.channelCount > 0, tapFormat.sampleRate > 0 else {
            throw EngineError.recognitionFailed("input device reports no usable format")
        }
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
        // installTap can throw an Objective-C NSException (device-specific
        // preconditions AVFoundation doesn't document). Swift can't catch
        // those — and here it's worse than a clean crash: startRecording()
        // runs inside a Swift concurrency Task (hotkey → toggle), and an
        // NSException unwinding through async frames corrupts the concurrency
        // runtime, killing the app moments LATER in an unrelated isolation
        // check (observed: delayed EXC_BAD_ACCESS in the SwiftUI App body).
        // TryCatch (ObjC @try/@catch bridge) converts it into a thrown
        // EngineError the controller surfaces as a visible error state.
        nonisolated(unsafe) let tapInput = input
        nonisolated(unsafe) let tapEngine = audioEngine
        var startError: Error?
        let exceptionReason = TryCatch.runCatchingException {
            tapInput.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { @Sendable buffer, _ in
                levelHandler?(rmsLevel(buffer))
                if let converted = try? converter.convert(buffer, to: outFormat) {
                    cont.yield(AnalyzerInput(buffer: converted))
                }
            }
            do { try tapEngine.start() }
            catch { startError = error }
        }
        if let exceptionReason {
            input.removeTap(onBus: 0)
            inputContinuation?.finish()
            inputContinuation = nil
            throw EngineError.recognitionFailed("audio capture setup failed: \(exceptionReason)")
        }
        if let startError { throw startError }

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
                self?.recognitionError = error
            }
        }
    }

    /// Best-effort redirect of the engine's input node to `deviceID`.
    /// `AVAudioInputNode` doesn't expose the modern `AUAudioUnit` (that's only
    /// on `AVAudioUnit` nodes inserted into the graph, e.g. effects) — the
    /// built-in I/O node only exposes the legacy `AudioUnit` handle via
    /// `audioUnit`, so this goes through `AudioUnitSetProperty` with the AUHAL
    /// `kAudioOutputUnitProperty_CurrentDevice` selector. Never throws: any
    /// failure (including a nil `audioUnit`) is swallowed and capture silently
    /// continues on whatever the system default device is.
    private func applyInputDevice(_ deviceID: AudioDeviceID, to input: AVAudioInputNode) {
        guard let audioUnit = input.audioUnit else { return }
        var deviceID = deviceID
        _ = AudioUnitSetProperty(audioUnit,
                                  kAudioOutputUnitProperty_CurrentDevice,
                                  kAudioUnitScope_Global,
                                  0,
                                  &deviceID,
                                  UInt32(MemoryLayout<AudioDeviceID>.size))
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
            throw EngineError.recognitionFailed(String(describing: error))
        }
        return transcript
    }
}

/// Normalized 0...1 loudness of a PCM buffer (RMS mapped from ~-50 dBFS...0).
/// File-private here so the render-thread tap can compute levels without
/// crossing into the engine's @MainActor isolation. This duplicated the
/// legacy engine's helper, which has since been removed.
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
