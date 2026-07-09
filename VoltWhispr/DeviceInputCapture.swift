import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio

/// Captures PCM buffers straight from ONE specific input device via a raw
/// AUHAL audio unit — deliberately NOT `AVAudioEngine.inputNode`.
///
/// Why not the engine: `inputNode` always spins up input IO on the *system
/// default* device before any redirect can take effect. When that default is
/// a Bluetooth device (AirPods), the spin-up flips it A2DP↔HFP, and coreaudiod
/// tears down and re-publishes the whole device table — reassigning every
/// AudioDeviceID mid-setup. Pinning any other mic then fails (stale-ID bind),
/// stalls (bound to a re-published device), or silently captures the wrong
/// mic; retrying re-triggers the churn it's waiting out. Observed live:
/// Razer 95→89 across one such flip, `kAudioUnitErr_InvalidPropertyValue`
/// (-10851) from the bind, and an app-freezing retry livelock.
///
/// A dedicated AUHAL bound directly to the chosen device never touches the
/// default device at all: pinned mics work while AirPods are connected, no
/// device churn is triggered, and AirPods playback stays in hi-fi A2DP while
/// dictating through another mic.
///
/// Threading: `start`/`stop` are called from the main actor by both owners
/// (`MicLevelMonitor`, `SpeechTranscriberEngine`); `handler` runs on the
/// CoreAudio IO thread. `unit`/`format` are set before `AudioOutputUnitStart`
/// and never mutated until `stop()`, so the render path reads frozen state —
/// hence `@unchecked Sendable`.
final class DeviceInputCapture: @unchecked Sendable {
    enum CaptureError: Error, CustomStringConvertible {
        case setupFailed(step: String, status: OSStatus)
        var description: String {
            switch self {
            case .setupFailed(let step, let status): return "\(step) failed (OSStatus \(status))"
            }
        }
    }

    private var unit: AudioUnit?
    private var format: AVAudioFormat?
    private let handler: @Sendable (AVAudioPCMBuffer) -> Void

    init(handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        self.handler = handler
    }

    deinit { stop() }

    /// Bind `deviceID` and start delivering buffers to `handler`. The device
    /// must be resolved (UID → ID) immediately before this call.
    /// Returns the delivered buffer format (Float32, non-interleaved, at the
    /// device's native rate and channel count).
    @discardableResult
    func start(deviceID: AudioDeviceID) throws -> AVAudioFormat {
        stop()

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw CaptureError.setupFailed(step: "find AUHAL component", status: -1)
        }
        var newUnit: AudioUnit?
        try check(AudioComponentInstanceNew(component, &newUnit), "instantiate AUHAL")
        guard let unit = newUnit else {
            throw CaptureError.setupFailed(step: "instantiate AUHAL", status: -1)
        }
        // From here on, dispose on any failure so a half-built unit never leaks.
        do {
            // Input on element 1 ON, output on element 0 OFF — capture-only.
            var enable: UInt32 = 1
            var disable: UInt32 = 0
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                                           kAudioUnitScope_Input, 1, &enable, 4), "enable input IO")
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                                           kAudioUnitScope_Output, 0, &disable, 4), "disable output IO")

            // Bind the device while the unit is uninitialized (the only state
            // in which AUHAL accepts a device change).
            var device = deviceID
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                           kAudioUnitScope_Global, 0, &device,
                                           UInt32(MemoryLayout<AudioDeviceID>.size)), "bind input device")

            // Hardware-side format of the bound device (element 1, input scope)
            // is the truth for rate/channels; the client format mirrors it in
            // Float32 non-interleaved so no rate conversion happens in AUHAL.
            var hwASBD = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                                           kAudioUnitScope_Input, 1, &hwASBD, &size), "read hardware format")
            guard hwASBD.mSampleRate > 0, hwASBD.mChannelsPerFrame > 0,
                  let clientFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                   sampleRate: hwASBD.mSampleRate,
                                                   channels: hwASBD.mChannelsPerFrame,
                                                   interleaved: false) else {
                throw CaptureError.setupFailed(step: "derive client format", status: -1)
            }
            var clientASBD = clientFormat.streamDescription.pointee
            try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
                                           kAudioUnitScope_Output, 1, &clientASBD,
                                           UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "set client format")

            var callback = AURenderCallbackStruct(
                inputProc: deviceInputRenderTrampoline,
                inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback,
                                           kAudioUnitScope_Global, 0, &callback,
                                           UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "set input callback")

            self.unit = unit
            self.format = clientFormat
            try check(AudioUnitInitialize(unit), "initialize AUHAL")
            try check(AudioOutputUnitStart(unit), "start AUHAL")
            return clientFormat
        } catch {
            self.unit = nil
            self.format = nil
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    /// Stops and tears down the unit. Idempotent. `AudioOutputUnitStop` drains
    /// the IO proc synchronously, so after this returns the handler will not
    /// be invoked again.
    func stop() {
        guard let unit else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
        self.format = nil
    }

    /// IO-thread render: pull the device's samples into a fresh PCM buffer and
    /// hand it to the owner. Any render error is dropped silently (the owner's
    /// liveness comes from buffers arriving, not from error plumbing).
    fileprivate func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                            _ timestamp: UnsafePointer<AudioTimeStamp>,
                            _ frames: UInt32) -> OSStatus {
        guard let unit, let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return noErr }
        buffer.frameLength = frames   // sizes the underlying ABL for the render
        let status = AudioUnitRender(unit, flags, timestamp, 1, frames, buffer.mutableAudioBufferList)
        if status == noErr {
            handler(buffer)
        }
        return status
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw CaptureError.setupFailed(step: step, status: status) }
    }
}

/// C-convention trampoline for the AUHAL input callback (C function pointers
/// can't capture context; `inRefCon` carries the capture instance, unretained —
/// owners keep the instance alive until `stop()`, which drains the IO proc).
private func deviceInputRenderTrampoline(inRefCon: UnsafeMutableRawPointer,
                                         ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                                         inTimeStamp: UnsafePointer<AudioTimeStamp>,
                                         inBusNumber: UInt32,
                                         inNumberFrames: UInt32,
                                         ioData: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
    Unmanaged<DeviceInputCapture>.fromOpaque(inRefCon).takeUnretainedValue()
        .render(ioActionFlags, inTimeStamp, inNumberFrames)
}
