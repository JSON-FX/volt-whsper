import Foundation

/// Pure decision for `resumeIfPaused`: resume only what we paused, and only if
/// that same app is still the Now Playing app and is currently paused — so we
/// never un-pause something the user started, nor fight a different app.
enum MediaResumeDecision {
    struct State: Equatable {
        let bundleIdentifier: String?
        let playing: Bool
    }
    static func shouldResume(rememberedBundleID: String, current: State?) -> Bool {
        guard let current, current.bundleIdentifier == rememberedBundleID else { return false }
        return current.playing == false
    }
}

/// Pauses/resumes the system "Now Playing" media session (Spotify, browser
/// audio, Apple Music, …) around a dictation, via the bundled
/// `ungive/mediaremote-adapter`. This is the only mechanism that still works on
/// macOS 15.4+/26 and reaches Chromium browsers. We never link the private
/// MediaRemote framework — we run the adapter's Perl entrypoint as a subprocess
/// (it borrows `/usr/bin/perl`'s `com.apple.perl` identity, which keeps the
/// MediaRemote entitlement) and read its JSON from stdout.
///
/// An `actor`: its subprocess/IO work runs off the main actor, and its
/// `pausedBundleID` memory mutates serially. Every failure degrades to a no-op.
actor NowPlayingMediaController: MediaPausing {
    /// bundleIdentifier of the app we paused, or nil if we paused nothing.
    private var pausedBundleID: String?

    private let perlPath = "/usr/bin/perl"
    private let scriptPath: String?
    private let frameworkPath: String?

    init() {
        scriptPath = Bundle.main.path(forResource: "mediaremote-adapter", ofType: "pl")
        frameworkPath = Bundle.main.privateFrameworksURL?
            .appendingPathComponent("MediaRemoteAdapter.framework").path
    }

    func pauseIfPlaying() async {
        guard let now = nowPlaying(), now.playing, let id = now.bundleIdentifier else {
            pausedBundleID = nil
            return
        }
        send(.pause)
        pausedBundleID = id
    }

    func resumeIfPaused() async {
        guard let id = pausedBundleID else { return }
        pausedBundleID = nil
        if MediaResumeDecision.shouldResume(rememberedBundleID: id, current: nowPlaying()) {
            send(.play)
        }
    }

    // MARK: - Adapter invocation

    private enum Command: String { case play = "0", pause = "1" }

    private func send(_ command: Command) {
        _ = runAdapter(["send", command.rawValue])
    }

    private func nowPlaying() -> MediaResumeDecision.State? {
        guard let data = runAdapter(["get"]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return MediaResumeDecision.State(
            bundleIdentifier: json["bundleIdentifier"] as? String,
            playing: json["playing"] as? Bool ?? false)
    }

    /// Runs `perl <script> <framework> <args…>`, returning stdout on a clean
    /// (status 0) exit, or nil on any failure (missing files, launch error,
    /// non-zero exit). Never throws.
    private func runAdapter(_ args: [String]) -> Data? {
        guard let scriptPath, let frameworkPath,
              FileManager.default.isExecutableFile(atPath: perlPath) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: perlPath)
        process.arguments = [scriptPath, frameworkPath] + args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // Read before waiting so a large payload can't deadlock the pipe.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return data
    }
}
