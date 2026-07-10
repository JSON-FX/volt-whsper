# Volt Whispr — Pause Media While Recording

**Date:** 2026-07-10
**Status:** Approved (design)
**Builds on:** the recording lifecycle in `DictationController` (`startRecording` / `stopAndClean` / `cancelRecording`), the DI + protocol-seam pattern used throughout the controller, and the `AppSettings` persistence pattern.

## Problem / goal

When you start a dictation, whatever is already playing keeps playing — Spotify, Apple Music, a YouTube tab, a podcast. That music bleeds into the mic environment and competes with your voice, hurting transcription clarity. Goal: **when recording starts, pause whatever is playing; when recording stops, resume it** — automatically, so you get a clean voice recording without manually hitting pause first.

The user explicitly wants this to cover **anything playing audio, including browser tabs** — not just dedicated music apps.

## Decisions (from brainstorming)

1. **Cover anything playing audio**, including Chromium/other browsers — via the system "Now Playing" session, not per-app scripting.
2. **Resume instantly when recording stops** (right after capture is drained), not after cleanup/paste finishes. Music is only silenced during actual recording.
3. **Only resume what we paused.** If nothing was playing at start, do nothing. If the user changes or starts other audio mid-recording, don't fight them.
4. **On by default**, toggleable in Dashboard → Settings (mirrors the `autoPaste` default-on pattern).
5. **Every exit path restores:** normal stop, cancel (✕), and errors all attempt resume.

## Approach & rationale

Use **[`ungive/mediaremote-adapter`](https://github.com/ungive/mediaremote-adapter)** (BSD-3-Clause) to drive macOS's system Now Playing controls. This is the approach the sibling dictation apps (TypeWhisper, FluidVoice, VoiceInk) converged on, and it is the only option that meets the requirements on macOS 26:

| Approach | Verdict |
|---|---|
| Raw `MediaRemote.framework` linked in-app | ❌ Apple broke direct in-app loading in macOS 15.4+; returns nothing. |
| Simulate the ⏯ media key (`NX_KEYTYPE_PLAY`) | ❌ It's a toggle: opens Apple Music when nothing is playing; also misses Chromium browsers. |
| AppleScript to Spotify / Apple Music | ❌ Can't pause browser/YouTube audio; triggers per-app Automation consent prompts. |
| **mediaremote-adapter (chosen)** | ✅ Explicit Pause/Play, reaches browsers, can query real play-state, supports macOS 26. |

**How the adapter works (the mechanism):** MediaRemote now only answers processes whose bundle id starts with `com.apple.`. The system Perl binary `/usr/bin/perl` is registered as `com.apple.perl5` and keeps the entitlement. The adapter is a Perl script (`mediaremote-adapter.pl`) that, when run by `/usr/bin/perl`, loads a small helper framework (`MediaRemoteAdapter.framework`) which reads/commands MediaRemote and prints JSON to stdout. So we **do not link any private framework into our app** — we run the adapter as a subprocess and read its output.

Adapter CLI surface we use (one command per invocation):

- `… get` → prints JSON for the current Now Playing item, including `playing: Bool` and `bundleIdentifier: String` (also `title`, `artist`, etc., which we ignore).
- `… send 1` → **Pause** (explicit, not a toggle).
- `… send 0` → **Play** (explicit).

**Caveat — not App Store eligible.** This uses a private Apple framework via a bundled Perl script. That is acceptable here: Volt Whispr is self-signed under a personal team, is `LSUIElement`, is **not sandboxed** (it already uses Accessibility, global hotkeys, and a device-pinned AUHAL), and is distributed personally. A sandboxed/App-Store build could not spawn the subprocess. This constraint is recorded under Risks.

## Architecture

A new isolated unit, `NowPlayingMediaController`, owns everything about talking to the adapter and remembering what it paused. It is injected into `DictationController` behind a `MediaPausing` protocol seam, exactly like `paster`, `pasteboard`, and `appContextReader` today. The controller calls it at the recording-lifecycle boundaries, gated by a settings toggle. Every failure degrades to "do nothing" — media control must never break or block dictation.

```
startRecording()  → engine.startRecording() succeeds → state = .recording
  IF settings.pauseMediaWhileRecording:
    Task { await mediaPauser.pauseIfPlaying() }   ← fire-and-forget; does NOT block capture start
      pauseIfPlaying: run `get`
        playing == true  → remember bundleIdentifier; run `send 1` (Pause); mark didPause
        playing == false → do nothing (nothing to resume later)

stop (stopAndClean) → engine.finishRecording() returns (capture fully drained)
  Task { await mediaPauser.resumeIfPaused() }      ← instant resume; cleanup/paste continue in background
      resumeIfPaused: IF didPause: run `get`
        current.bundleIdentifier == remembered && current.playing == false → run `send 0` (Play)
        else → leave it (user changed/started other audio) ; clear didPause either way
  … existing cleanup → clipboard → auto-paste …

cancelRecording() (✕)     → finishRecording() → resumeIfPaused()   (same as above)
stop/cleanup error paths  → resumeIfPaused()                       (always restore)
```

### Components (each small, one responsibility, testable)

- **`MediaPausing`** (`Sendable` protocol seam) with two async methods:
  - `func pauseIfPlaying() async` — query state; pause and remember only if something is playing.
  - `func resumeIfPaused() async` — resume only what we paused, only if it's still the paused Now Playing app; idempotent and safe to call when nothing was paused.

  The seam is `Sendable` because a `@MainActor` `DictationController` holds it and calls it from detached `Task`s. The implementation owns the paused-state, so the protocol is intentionally tiny (no return value needed by callers).

- **`NowPlayingMediaController`** (production `MediaPausing`): an **`actor`** — this both moves its subprocess/IO work off the main actor and serializes its mutable state, so overlapping start/stop calls can't corrupt what's remembered. Resolves the bundled adapter paths once (`Bundle.main` → `MediaRemoteAdapter.framework` and `mediaremote-adapter.pl`), and runs the adapter via `Process` (`/usr/bin/perl`, args `[scriptPath, frameworkPath, "get" | "send", …]`). Parses `get` JSON with `JSONSerialization`. Holds `private var paused: String?` (the remembered `bundleIdentifier`) as its memory of what to resume. All subprocess/IO errors, non-zero exits, missing-binary, and unparseable output are caught and treated as "no-op" (on pause: don't mark paused; on resume: clear state). Reads each subprocess to EOF / `waitUntilExit` so no zombie processes accumulate.

- **`AppSettings.pauseMediaWhileRecording: Bool`** — new persisted setting, default **true**, following the exact `autoPaste` idiom (`defaults.object(forKey:) != nil ? defaults.bool(...) : true`) plus a `Key.pauseMedia` entry and a `didSet` writer.

- **`DictationController` wiring**: add `private let mediaPauser: MediaPausing` and an init parameter. Call sites:
  - `startRecording()`: after `state = .recording`, if `settings.pauseMediaWhileRecording`, spawn `Task { await mediaPauser.pauseIfPlaying() }`.
  - `stopAndClean()`: immediately after `finishRecording()` returns (success path) and in its `catch`, spawn `Task { await mediaPauser.resumeIfPaused() }`.
  - `cancelRecording()`: after `finishRecording()`, spawn `Task { await mediaPauser.resumeIfPaused() }`.
  - Resume is unconditional on the setting at the moment of stop — it's a no-op unless we actually paused — so toggling the setting off mid-recording still restores what was paused.

- **`DictationApp.init()` wiring**: construct `NowPlayingMediaController()` and pass it to `DictationController`. (Under XCTest the controller is built directly in tests with a fake, so the real subprocess is never spawned in the test host.)

- **Settings UI** (`SettingsPane`): a `Toggle("Pause media while recording", isOn: $settings.pauseMediaWhileRecording)` with a short caption ("Pauses Spotify, browser audio, etc. while you dictate and resumes when you stop"), placed near the existing `autoPaste` toggle.

- **Bundled adapter files**: vendor `MediaRemoteAdapter.framework` and `mediaremote-adapter.pl` under `VoltWhispr/Vendor/mediaremote-adapter/` (with their BSD-3 `LICENSE`). Wire `project.yml` so the framework is embedded+signed (Copy Files → Frameworks, "Code Sign On Copy") and the `.pl` is copied into the bundle (Resources). The framework is re-signed by the existing Automatic signing / Development Team, so Gatekeeper and library validation accept it.

## Behavior details & edge cases

- **Start latency:** capture starts immediately; `pauseIfPlaying()` runs concurrently. The `get`→`send 1` round-trip (~100–250 ms of subprocess time) means up to ~0.15 s of music can bleed into the very start of the recording. This is an accepted trade for a snappy hotkey; the cleanup model easily absorbs a fraction of a second of background audio, and speech usually begins after a short beat.
- **Nothing playing at start:** `get` reports `playing == false` → we never pause, `didPause` stays clear → resume is a no-op. No accidental playback (explicit Pause, never the toggle key).
- **User changes audio mid-recording:** on resume we re-`get` and only send Play if the same `bundleIdentifier` is still Now Playing *and* is currently paused. Otherwise we leave it alone. Prevents pausing something the user just started or double-controlling a different app.
- **Resume happens after `finishRecording()` returns**, i.e. after capture is fully drained, so resumed audio can't leak into the tail of the recording.
- **Multiple simultaneous sources:** macOS exposes a single Now Playing session, so only that one is paused/resumed. Documented limitation, not a bug.
- **Rapid start/stop:** each lifecycle call spawns its own short-lived `Task`; because `NowPlayingMediaController` is an `actor`, its `paused` state mutates serially and overlapping calls resolve to a consistent value.

## Error handling

Media control is strictly best-effort and side-band to dictation. Any failure — `/usr/bin/perl` missing, framework not found, non-zero exit, timeout, malformed JSON, adapter unsupported on the OS — is caught inside `NowPlayingMediaController` and degrades to no-op: on pause it simply doesn't mark anything paused; on resume it clears state without sending. It never throws into `DictationController`, never blocks capture start, and never blocks stop/cleanup/paste (all calls are fire-and-forget `Task`s). If media never pauses, dictation behaves exactly as it does today.

## Testing

- **Controller behavior via a `FakeMediaPauser`** (a `Sendable` fake — an actor or lock-guarded class — that records calls):
  - `startRecording()` with the setting **on** calls `pauseIfPlaying()` once; with it **off**, never.
  - `stopAndClean()` calls `resumeIfPaused()` (success path and the `finishRecording`-throws path).
  - `cancelRecording()` calls `resumeIfPaused()`.
  - Resume fires on stop even if the setting was turned off after recording began (proves resume isn't gated by the current toggle).
- **`AppSettings`**: `pauseMediaWhileRecording` defaults to `true` when unset; round-trips through UserDefaults; absent-key vs. explicit-`false` distinguished (same assertion style as `autoPaste`).
- **Not unit-tested:** `NowPlayingMediaController`'s subprocess/JSON plumbing — it's the thin isolated seam that hits the real system (mirrors how `AXAppContextReader`'s live AX calls are left out of unit tests). Its "resume only what we paused" decision logic can be extracted into a pure helper (e.g. `shouldResume(remembered:current:) -> Bool`) and tested directly if we want coverage on the branch rules.

## Risks

- **Private API via bundled Perl.** Not App Store eligible; requires a non-sandboxed app (already the case). Recorded, accepted.
- **`/usr/bin/perl` longevity.** Apple has signalled that bundled scripting-language runtimes may be removed "in a future version of macOS." Perl still ships in macOS 26. If it's ever removed, `pauseIfPlaying` cleanly degrades to no-op (see Error handling), so the feature fails safe rather than breaking dictation. The adapter project is actively maintained against new macOS releases.
- **Framework signing.** The vendored `.framework` must be embedded with "Code Sign On Copy" so library validation accepts it under the app's identity; otherwise launch/first-use fails. Covered in the plan's bundling task and verified by actually pausing real audio.

## Scope / YAGNI

**In v1:** system Now Playing pause/resume via mediaremote-adapter, gated by a default-on setting, pause on record start, instant resume on stop, restore on cancel/error, "only resume what we paused," single Now Playing session.

**Explicitly deferred:** pausing/resuming *multiple* simultaneous audio sources; fade in/out instead of hard pause; per-app allow/deny lists for what may be paused; a live "media is paused" indicator in the recording pill; using the adapter's `stream` mode (one-shot `get` is sufficient).
