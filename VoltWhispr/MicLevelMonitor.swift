import Foundation
import AVFoundation
import AudioToolbox

/// Runs a lightweight audio tap on the selected input device while the settings
/// popover is open, publishing a smoothed 0...1 level so the UI can show whether
/// the mic is picking up sound. Separate from `SpeechTranscriberEngine` (which
/// only runs during dictation) — this exists purely to drive a live meter, and
/// is started/stopped with the popover's lifecycle. Degrades to level 0 on any
/// failure; never throws or crashes.
@MainActor
final class MicLevelMonitor: ObservableObject {
    @Published private(set) var level: Float = 0

    private var audioEngine: AVAudioEngine?

    /// (Re)start monitoring the given device UID (nil = system default).
    /// Safe to call repeatedly (e.g. on every dropdown change) — always tears
    /// down any prior engine first via `stop()`.
    func start(deviceUID: String?) {
        stop()

        // Fresh AVAudioEngine every call — the input unit's capture device can
        // only be changed while the unit is uninitialized, and it stays
        // initialized after first use.
        let engine = AVAudioEngine()
        let input = engine.inputNode

        let deviceID: AudioDeviceID? = {
            if let uid = deviceUID, let id = AudioDeviceManager.deviceID(forUID: uid) { return id }
            return AudioDeviceManager.defaultInputDeviceID()
        }()
        if let deviceID { setDevice(deviceID, on: input) }

        // prepare() AFTER setting the device so the input unit is initialized
        // against the selected device.
        engine.prepare()
        let rawFormat = input.outputFormat(forBus: 0)
        guard rawFormat.channelCount > 0, rawFormat.sampleRate > 0 else { level = 0; return }

        // The engine's post-prepare() format is a snapshot that can be STALE
        // after a device redirect (observed: 44100 Hz reported for every device
        // regardless of its real rate), which makes installTap throw an
        // NSException ("format.sampleRate == inputHWFormat.sampleRate"). Rebuild
        // the format from the device's authoritative native rate, queried
        // straight from CoreAudio, so it matches what installTap validates.
        var format = rawFormat
        if let deviceID, let nativeRate = AudioDeviceManager.nominalSampleRate(for: deviceID),
           nativeRate != rawFormat.sampleRate,
           let corrected = AVAudioFormat(commonFormat: rawFormat.commonFormat, sampleRate: nativeRate,
                                         channels: rawFormat.channelCount, interleaved: rawFormat.isInterleaved) {
            format = corrected
        }
        input.removeTap(onBus: 0)

        // Render-thread callback, so the block is @Sendable. `handler` hops back
        // to the main actor before touching `self`.
        let handler: @Sendable (Float) -> Void = { [weak self] lvl in
            Task { @MainActor in self?.apply(lvl) }
        }

        // installTap can throw an Objective-C NSException for undocumented,
        // device-specific preconditions, which Swift's do/catch cannot catch.
        // TryCatch (an ObjC @try/@catch bridge) makes it recoverable: a device
        // that can't be tapped just leaves the meter at 0 instead of crashing.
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

    /// Best-effort redirect of the engine's input node to `deviceID`. Never
    /// throws — any failure (including a nil `audioUnit`) is swallowed and
    /// monitoring silently continues on whatever the system default device is.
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
