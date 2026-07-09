import Foundation
import AVFoundation
import AudioToolbox

/// Runs a lightweight audio tap on the selected input device while the settings
/// popover is open, publishing a smoothed 0...1 level so the UI can show whether
/// the mic is picking up sound. Separate from `SpeechTranscriberEngine` (which
/// only runs during dictation) — this exists purely to drive a live meter, and
/// is started/stopped with the popover's lifecycle. Degrades to level 0 on any
/// failure; never throws or crashes.
///
/// Mirrors `SpeechTranscriberEngine.startRecording()`'s proven capture
/// sequence exactly (fresh engine → resolve/set device → `prepare()` →
/// read format → install tap → `start()`): that ordering is what makes a
/// switched input device actually capture instead of silently yielding
/// zero buffers, so it must not be reordered here either.
@MainActor
final class MicLevelMonitor: ObservableObject {
    @Published private(set) var level: Float = 0

    private var audioEngine: AVAudioEngine?

    /// (Re)start monitoring the given device UID (nil = system default).
    /// Safe to call repeatedly (e.g. on every dropdown change) — always tears
    /// down any prior engine first via `stop()`.
    func start(deviceUID: String?) {
        stop()

        // Fresh AVAudioEngine every call — see the type doc comment: the input
        // unit's capture device can only be changed while the unit is
        // uninitialized, and it stays initialized after first use.
        let engine = AVAudioEngine()
        let input = engine.inputNode

        let deviceID: AudioDeviceID? = {
            if let uid = deviceUID, let id = AudioDeviceManager.deviceID(forUID: uid) { return id }
            return AudioDeviceManager.defaultInputDeviceID()
        }()
        if let deviceID { setDevice(deviceID, on: input) }

        // prepare() AFTER setting the device — same ordering as
        // SpeechTranscriberEngine.startRecording(): this initializes the input
        // unit against the selected device, so the format read below reflects
        // THAT device instead of the previous/default one.
        engine.prepare()
        let format = input.outputFormat(forBus: 0)
        // A zero/invalid format is one known way installTap can throw; this
        // guard avoids the obviously-doomed attempt, but it is NOT sufficient
        // on its own — see the TryCatch wrap below for why.
        guard format.channelCount > 0, format.sampleRate > 0 else { level = 0; return }
        input.removeTap(onBus: 0)

        // Render-thread callback, so the block is @Sendable. `handler` is
        // itself a @Sendable closure (captured, not the tap's own body), and
        // it hops back to the main actor before touching `self` — mirrors the
        // `audioLevelHandler` plumbing in SpeechTranscriberEngine/DictationApp.
        let handler: @Sendable (Float) -> Void = { [weak self] lvl in
            Task { @MainActor in self?.apply(lvl) }
        }

        // installTap (and, in principle, prepare/start) can throw an
        // Objective-C NSException for undocumented, device-specific
        // preconditions — confirmed via a real crash report's Application
        // Specific Information: AVAudioNode.installTapOnBus threw from
        // inside this exact call, past the format guard above. Swift's
        // do/catch cannot catch NSException, so any such condition would
        // otherwise crash the whole app. TryCatch (a small ObjC @try/@catch
        // bridge) makes it recoverable: this device just can't be monitored,
        // so the meter stays at 0 instead of taking the app down.
        var startError: Error?
        let exceptionReason = TryCatch.runCatchingException {
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
                handler(micRMSLevel(buffer))
            }
            do { try engine.start() }
            catch { startError = error }
        }

        guard exceptionReason == nil, startError == nil else {
            input.removeTap(onBus: 0)
            audioEngine = nil
            level = 0
            return
        }
        audioEngine = engine
    }

    func stop() {
        if let e = audioEngine {
            e.stop()
            e.inputNode.removeTap(onBus: 0)
        }
        audioEngine = nil
        level = 0
    }

    private func apply(_ raw: Float) {
        // Simple attack/decay smoothing so the bar isn't jittery: jumps up
        // instantly on a loud sample, decays gradually on silence.
        level = max(raw, level * 0.85)
    }

    /// Best-effort redirect of the engine's input node to `deviceID`. Mirrors
    /// `SpeechTranscriberEngine.applyInputDevice`: never throws — any failure
    /// (including a nil `audioUnit`) is swallowed and monitoring silently
    /// continues on whatever the system default device is.
    private func setDevice(_ deviceID: AudioDeviceID, on input: AVAudioInputNode) {
        guard let audioUnit = input.audioUnit else { return }
        var deviceID = deviceID
        _ = AudioUnitSetProperty(audioUnit,
                                  kAudioOutputUnitProperty_CurrentDevice,
                                  kAudioUnitScope_Global,
                                  0,
                                  &deviceID,
                                  UInt32(MemoryLayout<AudioDeviceID>.size))
    }
}

/// Normalized 0...1 loudness of a PCM buffer (RMS mapped from ~-50 dBFS...0).
/// A free function (not a method) so it can be called from the @Sendable
/// render-thread tap without crossing into the monitor's @MainActor isolation.
/// Duplicates `SpeechTranscriberEngine`'s private `rmsLevel` — kept separate
/// since the two files are independent capture paths.
private func micRMSLevel(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channel = buffer.floatChannelData?[0] else { return 0 }
    let count = Int(buffer.frameLength)
    guard count > 0 else { return 0 }
    var sum: Float = 0
    for i in 0..<count { sum += channel[i] * channel[i] }
    let rms = (sum / Float(count)).squareRoot()
    let db = 20 * log10f(max(rms, 1e-7))
    return (min(0, max(-50, db)) + 50) / 50
}
