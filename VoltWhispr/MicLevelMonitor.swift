import Foundation
import AVFoundation

/// Runs a lightweight capture on the selected input device while the settings
/// popover is open, publishing a smoothed 0...1 level so the UI can show
/// whether the mic is picking up sound. Separate from `SpeechTranscriberEngine`
/// (which only runs during dictation) — this exists purely to drive a live
/// meter, and is started/stopped with the popover's lifecycle. Degrades to
/// level 0 on any failure; never throws or crashes.
///
/// Capture goes through `DeviceInputCapture` (a device-pinned AUHAL unit), so
/// selecting any mic works regardless of what the system default is — see
/// `DeviceInputCapture` for why `AVAudioEngine.inputNode` can't do this.
@MainActor
final class MicLevelMonitor: ObservableObject {
    @Published private(set) var level: Float = 0

    private var capture: DeviceInputCapture?

    /// (Re)start monitoring the given device UID (nil = system default).
    /// Safe to call repeatedly (e.g. on every dropdown change).
    func start(deviceUID: String?) {
        stop()

        // Resolve the pinned UID fresh (AudioDeviceIDs are transient), falling
        // back to the system default when unset or unplugged.
        let deviceID: AudioDeviceID? = {
            if let uid = deviceUID, let id = AudioDeviceManager.deviceID(forUID: uid) { return id }
            return AudioDeviceManager.defaultInputDeviceID()
        }()
        guard let deviceID else { return }

        // IO-thread callback; hop to the main actor before touching `self`.
        let capture = DeviceInputCapture { [weak self] buffer in
            let lvl = micRMSLevel(buffer)
            Task { @MainActor in self?.apply(lvl) }
        }
        do {
            try capture.start(deviceID: deviceID)
            self.capture = capture
        } catch {
            // Meter stays at 0 — the user can pick another source.
            self.capture = nil
        }
    }

    func stop() {
        capture?.stop()
        capture = nil
        level = 0
    }

    private func apply(_ raw: Float) {
        // Simple attack/decay smoothing so the bar isn't jittery: jumps up
        // instantly on a loud sample, decays gradually on silence.
        level = max(raw, level * 0.85)
    }
}

/// Normalized 0...1 loudness of a PCM buffer (RMS mapped from ~-50 dBFS...0).
/// A free function (not a method) so it can be called from the IO-thread
/// capture callback without crossing into the monitor's @MainActor isolation.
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
