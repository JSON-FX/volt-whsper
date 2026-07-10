# Pause Media While Recording — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a dictation starts, pause whatever is playing through the system Now Playing session (Spotify, Apple Music, browser/YouTube audio); when recording stops, resume it — for a cleaner voice recording.

**Architecture:** A `MediaPausing` protocol seam is injected into `DictationController` (same DI style as `paster`/`pasteboard`). The production conformer, `NowPlayingMediaController` (an `actor`), drives macOS's Now Playing session by running the bundled `ungive/mediaremote-adapter` Perl entrypoint as a subprocess — the only mechanism that still works on macOS 15.4+/26 and reaches Chromium browsers. The controller `await`s pause on start (gated by a setting) and resume on every stop/cancel/error path (unconditional, a no-op unless it paused). All media-control failures degrade to no-ops.

**Tech Stack:** Swift 6, SwiftUI, XCTest, XcodeGen (`project.yml`), `xcodebuild`; `ungive/mediaremote-adapter` (BSD-3) built from source via CMake and bundled (not linked).

## Global Constraints

- **Swift 6.0**, macOS **26.0** deployment target (from `project.yml`).
- **Non-sandboxed**, personal-team **Automatic** code signing (`DEVELOPMENT_TEAM: XJVWXPU2N9`). Spawning `/usr/bin/perl` is permitted.
- **Verified on this Mac:** `/usr/bin/perl` is identifier `com.apple.perl`, `flags=0x0(none)` (no hardened runtime / no library validation) — it loads our team-signed framework, and its `com.apple.*` identity grants the MediaRemote access the adapter needs.
- **XcodeGen globs directories.** Any task that **adds or removes a file** under `VoltWhispr/` or `VoltWhisprTests/`, or edits `project.yml`, MUST run `xcodegen generate` before building.
- **Adapter facts:** invoke as `/usr/bin/perl <script.pl> <framework-path> <cmd>`. `get` prints JSON with non-null keys `bundleIdentifier`, `playing`, `title`. `send 0` = Play (`kMRPlay`), `send 1` = Pause (`kMRPause`). The framework must be **bundled but NOT linked against**.
- **Media control is strictly best-effort:** it must never `throw` into `DictationController`, never block capture start, and never block stop/cleanup/paste. Any failure = no-op.
- **Test idioms:** `@MainActor` XCTest classes; mocks are `final class … @unchecked Sendable`; per-test UserDefaults via `UserDefaults(suiteName: "…\(UUID().uuidString)")!`.
- **Test/build commands** (run from repo root `/Users/jsonse/Documents/development/volt-whispr`):
  - Full suite: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' 2>&1 | tail -40`
  - One test: append `-only-testing:VoltWhisprTests/<Class>/<method>`
  - A run passed iff the output contains `** TEST SUCCEEDED **`.

---

## File Structure

**Created:**
- `VoltWhispr/MediaPausing.swift` — the `MediaPausing` protocol seam (tiny, `Sendable`).
- `VoltWhispr/NowPlayingMediaController.swift` — production `actor` conformer + the pure `MediaResumeDecision` helper.
- `VoltWhispr/Vendor/mediaremote-adapter/` — vendored `MediaRemoteAdapter.framework`, `mediaremote-adapter.pl`, `LICENSE` (Task 4).
- `VoltWhisprTests/MediaResumeDecisionTests.swift` — unit tests for the pure resume-decision helper.

**Modified:**
- `VoltWhispr/AppSettings.swift` — add `pauseMediaWhileRecording: Bool` (default on).
- `VoltWhispr/DictationController.swift` — inject `mediaPauser`; pause on start, resume on stop/cancel/error.
- `VoltWhispr/DictationApp.swift` — construct + inject `NowPlayingMediaController()`.
- `VoltWhispr/SettingsPane.swift` — a "Pause media while recording" settings card.
- `VoltWhisprTests/DictationControllerTests.swift` — `mediaPauser` in the `makeController` helper + behavior tests.
- `VoltWhisprTests/AppSettingsTests.swift` — default + persistence assertions for the new setting.
- `VoltWhisprTests/Support/Mocks.swift` — `MockMediaPauser`.
- `project.yml` — exclude `Vendor/` from the source glob, bundle the `.pl` as a resource, embed-but-not-link the framework.

---

## Task 1: Add the `pauseMediaWhileRecording` setting

**Files:**
- Modify: `VoltWhispr/AppSettings.swift`
- Test: `VoltWhisprTests/AppSettingsTests.swift`

**Interfaces:**
- Produces: `AppSettings.pauseMediaWhileRecording: Bool` (persisted; defaults to `true`).

- [ ] **Step 1: Write the failing tests**

In `VoltWhisprTests/AppSettingsTests.swift`, add this assertion to the end of `testDefaults()`:

```swift
        XCTAssertTrue(s.pauseMediaWhileRecording)   // default on
```

And add a new persistence test after `testAppContextEnabledAndAllowlistPersist()`:

```swift
    func testPauseMediaWhileRecordingPersists() {
        let d = makeDefaults()
        XCTAssertTrue(AppSettings(defaults: d).pauseMediaWhileRecording)   // default on
        AppSettings(defaults: d).pauseMediaWhileRecording = false
        XCTAssertFalse(AppSettings(defaults: d).pauseMediaWhileRecording)  // explicit false persists
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' -only-testing:VoltWhisprTests/AppSettingsTests 2>&1 | tail -40`
Expected: **build failure** — `value of type 'AppSettings' has no member 'pauseMediaWhileRecording'`.

- [ ] **Step 3: Add the setting**

In `VoltWhispr/AppSettings.swift`, add a key inside `private enum Key` (after `recordingPosition`):

```swift
        static let pauseMedia = "pauseMediaWhileRecording"
```

Add the published property after the `autoPaste` property (after line ~113):

```swift
    /// Whether starting a dictation pauses the system Now Playing session
    /// (Spotify, browser audio, Apple Music, …) and stopping resumes it.
    /// Defaults to on. See `MediaPausing` / `NowPlayingMediaController`.
    @Published var pauseMediaWhileRecording: Bool {
        didSet { defaults.set(pauseMediaWhileRecording, forKey: Key.pauseMedia) }
    }
```

Add the initializer line in `init(defaults:)` after the `autoPaste` init line (mirrors the `autoPaste` default-on idiom):

```swift
        self.pauseMediaWhileRecording = defaults.object(forKey: Key.pauseMedia) != nil
            ? defaults.bool(forKey: Key.pauseMedia) : true
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' -only-testing:VoltWhisprTests/AppSettingsTests 2>&1 | tail -40`
Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit**

```bash
git add VoltWhispr/AppSettings.swift VoltWhisprTests/AppSettingsTests.swift
git commit -m "feat: add pauseMediaWhileRecording setting (default on)"
```

---

## Task 2: `MediaPausing` seam + controller wiring

Introduces the protocol, a `MockMediaPauser`, a no-op `NowPlayingMediaController` stub (so the app compiles; the real body lands in Task 3), and wires `DictationController` to pause on start (gated) and resume on every exit path.

**Files:**
- Create: `VoltWhispr/MediaPausing.swift`
- Create: `VoltWhispr/NowPlayingMediaController.swift`
- Modify: `VoltWhispr/DictationController.swift`
- Modify: `VoltWhispr/DictationApp.swift`
- Modify: `VoltWhisprTests/Support/Mocks.swift`
- Test: `VoltWhisprTests/DictationControllerTests.swift`

**Interfaces:**
- Produces: `protocol MediaPausing: Sendable { func pauseIfPlaying() async; func resumeIfPaused() async }`
- Produces: `actor NowPlayingMediaController: MediaPausing` (no-op stub in this task)
- Produces (test): `final class MockMediaPauser: MediaPausing, @unchecked Sendable` with `pauseCount`/`resumeCount`
- Consumes: `AppSettings.pauseMediaWhileRecording` (Task 1)

- [ ] **Step 1: Create the protocol and the no-op production stub**

Create `VoltWhispr/MediaPausing.swift`:

```swift
import Foundation

/// Pauses/resumes the system "Now Playing" media session around a dictation.
///
/// `Sendable` because a `@MainActor` `DictationController` holds it and `await`s
/// it. Implementations own their paused-state, so callers need no return value.
/// Every call is best-effort: it must never throw and never block dictation.
protocol MediaPausing: Sendable {
    /// Pause the Now Playing app **only if** something is actually playing, and
    /// remember what was paused so `resumeIfPaused()` can restore exactly it.
    func pauseIfPlaying() async
    /// Resume what `pauseIfPlaying()` paused — only if that same app is still
    /// the Now Playing app and is still paused. A no-op if nothing was paused.
    func resumeIfPaused() async
}
```

Create `VoltWhispr/NowPlayingMediaController.swift` (temporary no-op; Task 3 fills it in):

```swift
import Foundation

/// Production `MediaPausing` — real implementation added in a later task.
actor NowPlayingMediaController: MediaPausing {
    func pauseIfPlaying() async {}
    func resumeIfPaused() async {}
}
```

- [ ] **Step 2: Add `MockMediaPauser`**

Append to `VoltWhisprTests/Support/Mocks.swift`:

```swift
// @unchecked Sendable: matches this file's other mocks — MockMediaPauser
// conforms to `MediaPausing: Sendable`, so the class must satisfy Sendable
// despite its mutable counters. `DictationController` `await`s these from the
// main actor and the methods don't suspend, so they run on the main actor —
// no real concurrent access, but the compiler can't derive that for a plain
// class with mutable stored properties.
final class MockMediaPauser: MediaPausing, @unchecked Sendable {
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    func pauseIfPlaying() async { pauseCount += 1 }
    func resumeIfPaused() async { resumeCount += 1 }
}
```

- [ ] **Step 3: Inject `mediaPauser` into `DictationController` (signature only)**

In `VoltWhispr/DictationController.swift`, add a stored property after `private let appContextReader: AppContextReading` (line ~38):

```swift
    private let mediaPauser: MediaPausing
```

Add the init parameter after `appContextReader: AppContextReading,` (line ~50):

```swift
         mediaPauser: MediaPausing,
```

And assign it in `init` after `self.appContextReader = appContextReader` (line ~61):

```swift
        self.mediaPauser = mediaPauser
```

- [ ] **Step 4: Wire the production construction site**

In `VoltWhispr/DictationApp.swift`, in the `DictationController(...)` call (after `appContextReader: AXAppContextReader(),`, line ~35), add:

```swift
            mediaPauser: NowPlayingMediaController(),
```

- [ ] **Step 5: Add `mediaPauser` to the test helper**

In `VoltWhisprTests/DictationControllerTests.swift`, add a parameter to `makeController` (after `appContextReader: AppContextReading = MockAppContextReader()`):

```swift
        mediaPauser: MockMediaPauser = MockMediaPauser()
```

And pass it in the `DictationController(...)` call inside `makeController` (after `appContextReader: appContextReader,`):

```swift
            mediaPauser: mediaPauser,
```

Also update the hand-rolled `DictationController(...)` in `testAppContextReadAndThreadedWhenEnabled` (it constructs the controller directly): add `mediaPauser: MockMediaPauser(),` after its `appContextReader: reader,` line.

- [ ] **Step 6: Write the failing behavior tests**

Add to `VoltWhisprTests/DictationControllerTests.swift` (before the closing brace):

```swift
    // MARK: - Media pause/resume

    /// Starting a recording with the setting on pauses media exactly once.
    func testStartPausesMediaWhenEnabled() async {
        let mp = MockMediaPauser()
        let c = makeController(mediaPauser: mp)   // default settings: pauseMedia on
        await c.toggle()                          // idle -> recording
        XCTAssertEqual(mp.pauseCount, 1)
    }

    /// With the setting off, starting a recording never touches media.
    func testStartDoesNotPauseMediaWhenDisabled() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "pm.\(UUID().uuidString)")!)
        s.pauseMediaWhileRecording = false
        let mp = MockMediaPauser()
        let c = makeController(settings: s, mediaPauser: mp)
        await c.toggle()
        XCTAssertEqual(mp.pauseCount, 0)
    }

    /// Stopping (the normal clean path) resumes media.
    func testStopResumesMedia() async {
        let mp = MockMediaPauser()
        let c = makeController(mediaPauser: mp)
        await c.toggle(); await c.toggle()        // record -> stop+clean
        XCTAssertEqual(mp.resumeCount, 1)
    }

    /// Cancelling (the pill's ✕) resumes media.
    func testCancelResumesMedia() async {
        let mp = MockMediaPauser()
        let c = makeController(mediaPauser: mp)
        await c.toggle()                          // recording
        await c.cancelRecording()
        XCTAssertEqual(mp.resumeCount, 1)
    }

    /// A finish/recognition error still resumes media (restore on every exit).
    func testResumeOnFinishError() async {
        let speech = MockSpeech()
        speech.finishError = SpeechTranscriberEngine.EngineError.recognitionFailed("boom")
        let mp = MockMediaPauser()
        let c = makeController(speech: speech, mediaPauser: mp)
        await c.toggle(); await c.toggle()
        XCTAssertEqual(mp.resumeCount, 1)
        guard case .error = c.state else { return XCTFail("expected error") }
    }

    /// Resume is NOT gated by the setting's current value: if the user turns the
    /// setting off mid-recording, stopping still restores what was paused.
    func testResumeFiresEvenIfSettingTurnedOffMidRecording() async {
        let s = AppSettings(defaults: UserDefaults(suiteName: "pm.\(UUID().uuidString)")!)
        let mp = MockMediaPauser()
        let c = makeController(settings: s, mediaPauser: mp)
        await c.toggle()                          // pause (setting on)
        s.pauseMediaWhileRecording = false        // user flips it off
        await c.toggle()                          // stop
        XCTAssertEqual(mp.resumeCount, 1)
    }
```

- [ ] **Step 7: Run the tests to verify they fail**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' -only-testing:VoltWhisprTests/DictationControllerTests 2>&1 | tail -50`
Expected: the six new tests FAIL (`XCTAssertEqual (0) is not equal to (1)`) because the controller doesn't call `mediaPauser` yet. (The suite still builds — the signature wiring from Steps 3–5 compiles.)

- [ ] **Step 8: Implement pause on start**

In `VoltWhispr/DictationController.swift`, change the `.idle, .done, .error` case in `toggle()` to `await` an async `startRecording()`:

```swift
        case .idle, .done, .error:
            await startRecording()
```

Replace the whole `startRecording()` method with an `async` version that pauses after capture has started:

```swift
    private func startRecording() async {
        resetAudioLevels()
        didAutoPaste = false
        do {
            try engine.startRecording()
            recordingStartedAt = Date()
            state = .recording
        } catch {
            state = .error(message(for: error))
            return
        }
        // Capture is already running (state set synchronously above), so awaiting
        // the pause here can't delay it — worst case a fraction of a second of
        // music bleeds into the very start, which cleanup absorbs.
        if settings.pauseMediaWhileRecording {
            await mediaPauser.pauseIfPlaying()
        }
    }
```

- [ ] **Step 9: Implement resume on stop, cancel, and error**

In `stopAndClean()`, add a resume in the `finishRecording()` `catch`, and one on the success path right after the transcript is captured:

```swift
        let transcript: String
        do {
            transcript = try await engine.finishRecording()
        } catch {
            await mediaPauser.resumeIfPaused()
            state = .error(message(for: error))
            return
        }
        await mediaPauser.resumeIfPaused()
```

(The success-path `resumeIfPaused()` goes immediately after the `do/catch`, before the empty-transcript `guard`, so media resumes the instant capture is drained — before the slower cleanup/paste.)

In `cancelRecording()`, add the resume after `finishRecording()`:

```swift
    func cancelRecording() async {
        guard case .recording = state else { return }
        _ = try? await engine.finishRecording()
        await mediaPauser.resumeIfPaused()
        resetAudioLevels()
        state = .idle
    }
```

- [ ] **Step 10: Run the full suite to verify green**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' 2>&1 | tail -50`
Expected: `** TEST SUCCEEDED **` (new media tests pass; every pre-existing test still passes — they don't inspect the mock, and state transitions are unchanged).

- [ ] **Step 11: Commit**

```bash
git add VoltWhispr/MediaPausing.swift VoltWhispr/NowPlayingMediaController.swift \
        VoltWhispr/DictationController.swift VoltWhispr/DictationApp.swift \
        VoltWhisprTests/Support/Mocks.swift VoltWhisprTests/DictationControllerTests.swift
git commit -m "feat: pause media on record start, resume on stop/cancel/error"
```

---

## Task 3: Real `NowPlayingMediaController` (adapter subprocess)

Replaces the no-op stub with the real implementation and extracts the pure resume-decision as a unit-tested helper. (The subprocess/JSON plumbing itself is verified live in Task 4, mirroring how `AXAppContextReader`'s real system calls are left out of unit tests.)

**Files:**
- Modify: `VoltWhispr/NowPlayingMediaController.swift`
- Test: `VoltWhisprTests/MediaResumeDecisionTests.swift`

**Interfaces:**
- Produces: `enum MediaResumeDecision { struct State { let bundleIdentifier: String?; let playing: Bool }; static func shouldResume(rememberedBundleID: String, current: State?) -> Bool }`
- The `actor NowPlayingMediaController` keeps the same `MediaPausing` conformance from Task 2 (no controller changes).

- [ ] **Step 1: Write the failing tests for the pure helper**

Create `VoltWhisprTests/MediaResumeDecisionTests.swift`:

```swift
import XCTest
@testable import VoltWhispr

final class MediaResumeDecisionTests: XCTestCase {
    private func state(_ id: String?, _ playing: Bool) -> MediaResumeDecision.State {
        MediaResumeDecision.State(bundleIdentifier: id, playing: playing)
    }

    func testResumesWhenSameAppStillPaused() {
        XCTAssertTrue(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client",
            current: state("com.spotify.client", false)))
    }

    func testDoesNotResumeWhenSameAppNowPlaying() {
        XCTAssertFalse(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client",
            current: state("com.spotify.client", true)))
    }

    func testDoesNotResumeWhenDifferentAppIsNowPlaying() {
        XCTAssertFalse(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client",
            current: state("com.apple.Safari", false)))
    }

    func testDoesNotResumeWhenNothingIsNowPlaying() {
        XCTAssertFalse(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client", current: nil))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

First regenerate (new test file): `xcodegen generate`
Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' -only-testing:VoltWhisprTests/MediaResumeDecisionTests 2>&1 | tail -40`
Expected: **build failure** — `cannot find 'MediaResumeDecision' in scope`.

- [ ] **Step 3: Implement the real controller + helper**

Replace the entire contents of `VoltWhispr/NowPlayingMediaController.swift` with:

```swift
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
```

- [ ] **Step 4: Run the helper tests to verify green**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' -only-testing:VoltWhisprTests/MediaResumeDecisionTests 2>&1 | tail -40`
Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 5: Run the full suite (regression)**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' 2>&1 | tail -40`
Expected: `** TEST SUCCEEDED **`. (The controller tests still pass with `MockMediaPauser`; the real actor is only constructed by the app, not the tests.)

- [ ] **Step 6: Commit**

```bash
git add VoltWhispr/NowPlayingMediaController.swift VoltWhisprTests/MediaResumeDecisionTests.swift
git commit -m "feat: implement NowPlayingMediaController via mediaremote-adapter subprocess"
```

---

## Task 4: Vendor + bundle the adapter, verify end-to-end

Builds the adapter framework from source, vendors the two runtime files, wires `project.yml` to bundle-not-link the framework, and verifies real audio pauses/resumes. This is the task that makes Task 3's code actually do something.

**Files:**
- Create: `VoltWhispr/Vendor/mediaremote-adapter/MediaRemoteAdapter.framework` (built binary)
- Create: `VoltWhispr/Vendor/mediaremote-adapter/mediaremote-adapter.pl`
- Create: `VoltWhispr/Vendor/mediaremote-adapter/LICENSE`
- Modify: `project.yml`

- [ ] **Step 1: Build the framework from source**

In a scratch directory (NOT inside the repo):

```bash
cd /tmp
rm -rf mediaremote-adapter
git clone https://github.com/ungive/mediaremote-adapter.git
cd mediaremote-adapter
git checkout v0.7.6      # pin to a known release
mkdir build && cd build
cmake ..
cmake --build .
ls -d MediaRemoteAdapter.framework   # expect: MediaRemoteAdapter.framework
```

Expected: `./build/MediaRemoteAdapter.framework` exists.

- [ ] **Step 2: Sanity-check the adapter works on this Mac (before bundling)**

Play something (e.g. Spotify or a YouTube tab), then:

```bash
cd /tmp/mediaremote-adapter
/usr/bin/perl bin/mediaremote-adapter.pl "$(pwd)/build/MediaRemoteAdapter.framework" get
```

Expected: a JSON line containing `"playing":true` and a `"bundleIdentifier":"…"`. Then confirm control:

```bash
/usr/bin/perl bin/mediaremote-adapter.pl "$(pwd)/build/MediaRemoteAdapter.framework" send 1   # pauses
/usr/bin/perl bin/mediaremote-adapter.pl "$(pwd)/build/MediaRemoteAdapter.framework" send 0   # resumes
```

If `get` prints nothing or errors, STOP and diagnose here — nothing downstream can work until this does.

- [ ] **Step 3: Vendor the runtime files into the repo**

```bash
cd /Users/jsonse/Documents/development/volt-whispr
mkdir -p VoltWhispr/Vendor/mediaremote-adapter
cp -R /tmp/mediaremote-adapter/build/MediaRemoteAdapter.framework VoltWhispr/Vendor/mediaremote-adapter/
cp /tmp/mediaremote-adapter/bin/mediaremote-adapter.pl VoltWhispr/Vendor/mediaremote-adapter/
cp /tmp/mediaremote-adapter/LICENSE VoltWhispr/Vendor/mediaremote-adapter/
ls -R VoltWhispr/Vendor/mediaremote-adapter | head
```

- [ ] **Step 4: Confirm the vendored tree isn't git-ignored**

```bash
git check-ignore VoltWhispr/Vendor/mediaremote-adapter/mediaremote-adapter.pl || echo "NOT ignored (good)"
```

Expected: `NOT ignored (good)`. If any path IS ignored, add `!VoltWhispr/Vendor/` un-ignore rules to `.gitignore` so the vendored files can be committed.

- [ ] **Step 5: Wire `project.yml`**

In `project.yml`, replace the `VoltWhispr` target's `sources:` block:

```yaml
    sources:
      - VoltWhispr
```

with:

```yaml
    sources:
      - path: VoltWhispr
        excludes:
          - "Vendor"
      # The adapter's Perl entrypoint, copied into the app bundle's Resources.
      - path: VoltWhispr/Vendor/mediaremote-adapter/mediaremote-adapter.pl
        buildPhase: resources
    # The MediaRemote adapter framework is BUNDLED (embedded + signed) but NOT
    # linked — /usr/bin/perl dlopens it at runtime; our app never links it.
    dependencies:
      - framework: VoltWhispr/Vendor/mediaremote-adapter/MediaRemoteAdapter.framework
        embed: true
        codeSign: true
        link: false
```

- [ ] **Step 6: Regenerate and build**

```bash
xcodegen generate
xcodebuild build -scheme VoltWhispr -destination 'platform=macOS' 2>&1 | tail -30
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 7: Confirm the files landed in the built app**

```bash
APP=$(ls -d "$HOME"/Library/Developer/Xcode/DerivedData/VoltWhispr-*/Build/Products/Debug/VoltWhispr.app | head -1)
ls "$APP/Contents/Resources/mediaremote-adapter.pl"
ls -d "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
codesign -dv "$APP/Contents/Frameworks/MediaRemoteAdapter.framework" 2>&1 | grep -i TeamIdentifier
```

Expected: both paths exist; the framework shows our `TeamIdentifier` (re-signed on copy).

- [ ] **Step 8: Verify the full suite still builds/passes**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' 2>&1 | tail -40`
Expected: `** TEST SUCCEEDED **`.

- [ ] **Step 9: Manual end-to-end verification** (record the results in the commit message)

Install the signed Release and exercise the real behavior:

```bash
./scripts/install.sh
```

Then verify each case (all with the setting ON, its default):
1. **Spotify:** play a track → press the dictation hotkey → Spotify pauses within ~0.2 s. Speak, stop → Spotify resumes.
2. **Browser:** play a YouTube tab (Chrome/Arc/Safari) → start dictation → the tab pauses → stop → it resumes.
3. **Nothing playing:** with all audio stopped, start + stop a dictation → no music ever starts (no accidental Apple Music launch), dictation behaves exactly as before.
4. **Cancel:** play audio → start dictation → click the pill's ✕ → audio resumes.
5. **Setting off:** Dashboard → Settings → turn the toggle off (after Task 5) → play audio → dictation does NOT pause it.

If a case fails, debug before committing. Common issues: framework not embedded (Step 7), or `get` returning nothing (re-run Step 2's direct check).

- [ ] **Step 10: Commit**

```bash
git add VoltWhispr/Vendor project.yml .gitignore
git commit -m "build: bundle ungive/mediaremote-adapter (BSD-3) and embed-not-link the framework

Verified live: pauses/resumes Spotify + browser audio on record start/stop;
no accidental playback when nothing is playing; cancel restores audio."
```

---

## Task 5: Settings toggle UI

Exposes the setting in Dashboard → Settings, matching the existing `SettingsCard` idiom.

**Files:**
- Modify: `VoltWhispr/SettingsPane.swift`

- [ ] **Step 1: Add the card**

In `VoltWhispr/SettingsPane.swift`, add `pauseMediaCard` to the `VStack` in `body`, immediately after `autoPasteCard`:

```swift
                autoPasteCard
                pauseMediaCard
```

Add the card definition after the `autoPasteCard` computed property (after its closing brace, ~line 164):

```swift
    // MARK: - Pause media

    private var pauseMediaCard: some View {
        SettingsCard(
            icon: "pause.circle",
            title: "Pause media while recording",
            subtitle: "Silence Spotify, browser audio, and other playback while you dictate, then resume it when you stop."
        ) {
            Toggle("Pause playback during dictation", isOn: $settings.pauseMediaWhileRecording)
                .toggleStyle(.switch)
        }
    }
```

- [ ] **Step 2: Build and verify the toggle**

```bash
xcodebuild build -scheme VoltWhispr -destination 'platform=macOS' 2>&1 | tail -20
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] **Step 3: Manual check**

`./scripts/install.sh`, open the Dashboard → Settings. Confirm the "Pause media while recording" card appears after Auto-paste, defaults ON, and toggling it off then on persists across relaunch (it writes `AppSettings.pauseMediaWhileRecording`). Flip it off and confirm dictation no longer pauses playing audio; flip it on and confirm it does.

- [ ] **Step 4: Commit**

```bash
git add VoltWhispr/SettingsPane.swift
git commit -m "feat: Settings toggle for pause-media-while-recording"
```

---

## Self-Review

**Spec coverage:**
- Universal coverage via system Now Playing → Tasks 3–4 (adapter). ✓
- Instant resume on stop → Task 2 Step 9 (resume right after `finishRecording`, before cleanup). ✓
- Only resume what we paused → Task 3 (`MediaResumeDecision.shouldResume`, same-bundle-and-still-paused). ✓
- On by default + Settings toggle → Task 1 (default true) + Task 5 (UI). ✓
- Restore on stop/cancel/error → Task 2 Steps 8–9 + tests. ✓
- `MediaPausing` seam, actor impl, DI like existing collaborators → Tasks 2–3. ✓
- Bundled-not-linked framework + `.pl` resource, re-signed → Task 4 (`project.yml`). ✓
- Best-effort/no-op-on-failure → Task 3 `runAdapter` returns nil on any failure; controller `await`s a non-throwing protocol. ✓
- Not App Store eligible / perl longevity risk → recorded in spec; Task 4 verifies live; failure degrades to no-op. ✓

**Placeholder scan:** No TBD/TODO; every code step shows complete code; every command has an expected result. ✓

**Type consistency:** `MediaPausing.pauseIfPlaying()/resumeIfPaused()` used identically in the protocol (Task 2), mock (Task 2), controller calls (Task 2), and actor (Tasks 2–3). `MediaResumeDecision.State(bundleIdentifier:playing:)` and `shouldResume(rememberedBundleID:current:)` match between the tests (Task 3 Step 1) and the implementation (Task 3 Step 3). `AppSettings.pauseMediaWhileRecording` consistent across Tasks 1, 2, 5. ✓
