# Volt Whispr — Design Spec

Date: 2026-07-08
Status: Approved for implementation planning
Source of truth: this document (supersedes `PRD.md` where they differ — see §2)

## 1. Overview

Volt Whispr is a macOS **menu-bar-only** utility for personal, local voice
dictation. The user presses a global hotkey, speaks, presses it again; the app
transcribes on-device, cleans up the transcript, and places the polished result
on the clipboard for manual paste.

Single-user personal tool. Not for App Store distribution.

Pipeline: **hotkey → mic capture → on-device speech-to-text → cleanup → clipboard.**
The only stage that can touch the network is cleanup, and only in the Claude
configuration. **Audio never leaves the Mac in any configuration.**

## 2. Revisions to the PRD

Decisions made during brainstorming that change the original `PRD.md`:

1. **Cleanup engine is pluggable, not Anthropic-only.** Default is Apple
   Intelligence (on-device); Claude is a fallback / opt-in alternative with a
   multi-model picker. Revises PRD §4 ("No support for non-Anthropic cleanup
   providers") and §7.3.
2. **Deployment target is macOS 26.0+** (was "macOS 13+"). Required for the
   Foundation Models framework. Acceptable — this is a personal tool for a
   macOS 26.3 machine.
3. **The global hotkey is configurable**, with default **⌃⌥Space**
   (Control-Option-Space). Revises PRD §4 ("No configurable hotkey UI") and
   resolves §13 open question 1.
4. **On-device recognition unavailability is a hard error** — never silently
   fall back to server-based recognition. Resolves PRD §13 open question 2 in
   favor of erroring out (matches the privacy guarantee).

Everything else in the PRD stands.

## 3. Architecture

```
        ⌃⌥Space (configurable global hotkey, Carbon RegisterEventHotKey)
                        │  toggle
                        ▼
             Mic capture (AVAudioEngine)
                        │
                        ▼
   On-device STT (SFSpeechRecognizer, requiresOnDeviceRecognition = true)
                        │  final plain-text transcript
                        ▼
              ┌──────── CleanupProvider ────────┐
              │                                 │
   🍎 AppleIntelligenceCleanupService   ☁️ ClaudeCleanupService
      (FoundationModels, on-device,       (Anthropic Messages API;
       DEFAULT — nothing leaves Mac)       Haiku default; Sonnet/Opus/
              │                             Fable selectable)
              └────────────────┬────────────────┘
                               ▼  cleaned text
                     Clipboard (NSPasteboard.general)
```

Everything above the CleanupProvider boundary is on-device. In the default
(Apple Intelligence) configuration the entire pipeline is on-device. In the
Claude configuration, the single network boundary is the plain-text
transcript-out / cleaned-text-in call to `api.anthropic.com`.

## 4. Components

| File | Responsibility |
|---|---|
| `DictationApp.swift` | `@main` entry point; `MenuBarExtra` scene; owns the `DictationController`. |
| `DictationController.swift` | `@MainActor` `ObservableObject`. Owns app state (§5 state machine). Orchestrates hotkey → record → cleanup → clipboard. Selects the cleanup provider (§6). Requests permissions. |
| `SpeechDictationEngine.swift` | Mic capture + on-device transcription. Async finalize. Enforces on-device-only. (§7) |
| `CleanupProvider.swift` | `protocol CleanupProvider { func clean(_ transcript: String) async throws -> String }`. Holds the shared system prompt and a `CleanupError` type. |
| `AppleIntelligenceCleanupService.swift` | On-device cleanup via `FoundationModels`. Availability check + one-shot `respond(to:)`. |
| `ClaudeCleanupService.swift` | Anthropic Messages API cleanup, parameterized by model. Reads key from Keychain. (§6) |
| `KeychainHelper.swift` | `save(_:)`, `readAPIKey()`, `deleteAPIKey()` via the Security framework. Scoped to the app's service identifier. |
| `AppSettings.swift` | Non-secret preferences (cleanup engine, Claude model, hotkey keyCode+modifiers) persisted in `UserDefaults`. `ObservableObject`. |
| `HotkeyManager.swift` | Global hotkey registration via Carbon `RegisterEventHotKey`. Dynamic re-registration when the hotkey changes. Callback into the controller. |
| `MenuBarView.swift` | SwiftUI popover: status line, last result (truncated), settings (engine picker, model picker, API key field, hotkey recorder). |
| `Info.plist` | `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`, `LSUIElement = YES`. |

Reference drafts (`DictationApp`, `SpeechDictationEngine`, `ClaudeCleanupService`)
exist in `reference/` and are unverified; treat them as a starting point.
`SpeechDictationEngine` and `ClaudeCleanupService` need the changes in §6–§7.

## 5. State machine

Owned by `DictationController`; drives the menu bar icon and popover.

```
idle ──hotkey──▶ recording ──hotkey──▶ cleaning ──▶ done ──(auto ~4s)──▶ idle
  ▲                                                                        │
  └──────────────────────── error(message) ◀── any step ──────────────────┘
```

| State | Icon (SF Symbol) | Meaning |
|---|---|---|
| `idle` | `waveform.circle` | Ready. Safe to start. |
| `recording` | `waveform.circle.fill` (red/accent tint) | Capturing + transcribing. |
| `cleaning` | progress spinner | Cleanup in flight (never mistaken for a hang). |
| `done` | `checkmark.circle` + truncated result | Result on clipboard; auto-returns to `idle` after ~4s. |
| `error(message)` | `exclamationmark.triangle` + short message | Recoverable error; user can retry. |

State is a Swift enum with associated values where needed
(`case error(String)`, `case done(preview: String)`). Transitions happen on the
main actor.

## 6. Cleanup provider abstraction & selection

### 6.1 Shared interface

```swift
protocol CleanupProvider {
    func clean(_ transcript: String) async throws -> String
}

enum CleanupError: Error {
    case appleIntelligenceUnavailable(reason: String)
    case missingAPIKey
    case network(String)
    case apiError(String)
    case refused          // e.g. Fable safety classifier
    case invalidResponse
    case emptyTranscript
}
```

Shared system prompt (both providers): remove filler words and false starts,
fix punctuation and capitalization, never change meaning or add content, output
only the cleaned text with no preamble or quotes. (Same as the reference draft.)

### 6.2 Providers

- **`AppleIntelligenceCleanupService`** — uses `FoundationModels`. Intended shape
  (exact symbols verified at implementation against Apple docs):
  ```swift
  import FoundationModels
  // availability: SystemLanguageModel.default.availability
  //   → .available | .unavailable(.deviceNotEligible|.appleIntelligenceNotEnabled|.modelNotReady)
  let session = LanguageModelSession(instructions: cleanupInstructions)
  let response = try await session.respond(to: transcript)
  return response.content
  ```
  If unavailable, throw `.appleIntelligenceUnavailable(reason:)`.

- **`ClaudeCleanupService`** — `POST https://api.anthropic.com/v1/messages` via
  `URLSession`. Headers: `Content-Type: application/json`, `x-api-key: <key>`,
  `anthropic-version: 2023-06-01`. Body: `model`, `max_tokens: 4096`, `system`,
  `messages: [{role:"user", content: transcript}]`. **No `thinking` field**
  (cleanup is a simple transform; keeps latency/cost low; Haiku doesn't support
  it). Parse `content[]`, take the first block with `type == "text"`, trim
  whitespace. Non-200 → `.apiError`; `stop_reason == "refusal"` (possible on
  Fable) → `.refused`; transport failure → `.network`.

### 6.3 Model picker (Claude)

Display name → model ID. Haiku is the default.

| Display | Model ID |
|---|---|
| Haiku 4.5 (fast, default) | `claude-haiku-4-5` (≡ `claude-haiku-4-5-20251001`) |
| Sonnet 5 | `claude-sonnet-5` |
| Opus 4.8 | `claude-opus-4-8` |
| Fable 5 | `claude-fable-5` |

### 6.4 Selection logic (in `DictationController`, at cleanup time)

```
engine == .appleIntelligence (default):
    Apple Intelligence available?  → AppleIntelligenceCleanupService      (100% local)
    else Claude key present?       → ClaudeCleanupService(selectedModel)  (automatic fallback)
    else                           → error("Enable Apple Intelligence or add a Claude API key")
engine == .claude:
    Claude key present?            → ClaudeCleanupService(selectedModel)
    else                           → error("Add a Claude API key in Settings")
```

Availability is re-checked at cleanup time (Apple Intelligence can be toggled or
still downloading). Settings surfaces current availability status.

## 7. Speech engine

- **On-device only.** Set `request.requiresOnDeviceRecognition = true`. If
  `recognizer.supportsOnDeviceRecognition == false` (or recognizer/`isAvailable`
  is false), do **not** start; surface an error. Never use server recognition.
- **Async finalization (correctness fix).** The draft cancels the recognition
  task and returns the last *partial* synchronously, which can truncate the
  tail. Instead, `finishRecording()` is `async`: call `request.endAudio()`, await
  the recognition callback with `result.isFinal == true` and read
  `result.bestTranscription.formattedString`; fall back to the last tracked
  partial if `isFinal` doesn't arrive within ~1.5s. Then tear down the engine +
  tap.
- **Permissions.** `requestPermissions()` requests speech recognition
  authorization (`SFSpeechRecognizer.requestAuthorization`) and microphone
  access (`AVCaptureDevice.requestAccess(for: .audio)`); both must be authorized.
- Empty/whitespace-only transcript → skip cleanup, return to `idle` (or a brief
  "nothing heard" done state).
- English (`en-US`) only for v1.

## 8. Hotkey

- **Default: ⌃⌥Space** (Control + Option + Space; Space keyCode 49; Carbon
  modifiers `controlKey | optionKey`).
- **Configurable.** A hotkey recorder in Settings captures a key event, stores
  `keyCode` + modifier flags in `AppSettings` (`UserDefaults`). `HotkeyManager`
  unregisters and re-registers on change.
- Carbon `RegisterEventHotKey` + an event handler that toggles recording. Cocoa
  `NSEvent.ModifierFlags` are translated to Carbon modifier masks for
  registration.
- The active hotkey is displayed in the popover.
- **Known caveat (documented):** ⌃⌥Space is macOS's default "Select next input
  source" shortcut for users with multiple input sources. Configurability lets
  the user pick another combo if it clashes.

## 9. Settings & persistence

- **API key → Keychain only** (Security framework), scoped to the app's service
  identifier. Never in `UserDefaults`, plist, or plaintext. User can clear/replace.
- **Non-secret prefs → `UserDefaults`** (`AppSettings`): cleanup engine, selected
  Claude model, hotkey (keyCode + modifiers). PRD-compliant (only the *key* is
  forbidden from `UserDefaults`).

## 10. Menu bar UI (`MenuBarView`)

- `MenuBarExtra` with `.menuBarExtraStyle(.window)`; no Dock icon
  (`LSUIElement`), no main window.
- Sections: **status** (current state + last result truncated); **settings** —
  cleanup engine picker (Apple Intelligence / Claude) with live Apple
  Intelligence availability; Claude model picker; API key `SecureField` with
  save + clear; hotkey recorder showing the active combo.

## 11. Permissions & entitlements

- `Info.plist`: `NSMicrophoneUsageDescription`,
  `NSSpeechRecognitionUsageDescription`, `LSUIElement = YES`.
- No App Sandbox required for a personal non-distributed build. If sandbox is
  enabled later, add the audio-input entitlement.
- Code signing: free Apple ID / Personal Team is sufficient. No paid Developer
  Program.

## 12. Error handling matrix

| Condition | Surfaced as |
|---|---|
| Mic/speech permission denied | `error` state with guidance to grant in System Settings |
| On-device recognition unavailable | `error` state; recording does not start |
| Apple Intelligence unavailable + no Claude key | `error`: enable AI or add a key |
| Missing Claude key (Claude engine) | `error`: add a key in Settings |
| Network unreachable (Claude) | `error`: network message; transcript preserved |
| API/auth error (Claude) | `error`: API message |
| Fable safety refusal | `error`: refused; suggest another model |
| No speech captured | benign; return to `idle` |

No path may crash on these — all are expected, recoverable states.

## 13. Testing / verification

- **Automated (unit, no hardware/permissions):**
  - `KeychainHelper` save → read → delete round-trip.
  - `ClaudeCleanupService` request-body construction (correct URL, headers,
    JSON) and response parsing (text extraction, non-200 → error, refusal →
    error) using an injected/mock `URLSession`.
  - `DictationController` state transitions and provider-selection logic
    (Apple-available, fallback-to-Claude, missing-key, Claude-only) with mock
    providers.
- **Manual (GUI / permissions / hardware — PRD §11 acceptance):**
  - Build & run in Xcode with a free Apple ID.
  - Hotkey toggles recording from another focused app.
  - On-device transcription with network disabled.
  - Cleanup via Apple Intelligence (default) and via Claude (each model).
  - Cleaned result on clipboard; status reflects idle/recording/cleaning/done/error.
  - Key persists across restarts (Keychain).
  - No crash on denied permissions or offline.

## 14. Project scaffolding

- **XcodeGen.** `project.yml` declares the `VoltWhispr` app target (macOS 26.0
  deployment, Swift, `LSUIElement`, Info.plist keys, Personal Team signing). Run
  `brew install xcodegen && xcodegen generate` to produce `VoltWhispr.xcodeproj`,
  which opens and runs normally in Xcode 26. The generated `.xcodeproj` is a
  build artifact; `project.yml` is the source of truth (add files by editing it
  / letting it glob the source dir).
- `git init` the development directory; commit `project.yml`, sources, spec,
  and a `.gitignore` (ignore the generated `.xcodeproj`, build products,
  `.DS_Store`).
- Target layout:
  ```
  volt-whispr/
  ├── project.yml
  ├── PRD.md
  ├── docs/superpowers/specs/2026-07-08-volt-whispr-design.md
  └── VoltWhispr/
      ├── DictationApp.swift
      ├── DictationController.swift
      ├── SpeechDictationEngine.swift
      ├── CleanupProvider.swift
      ├── AppleIntelligenceCleanupService.swift
      ├── ClaudeCleanupService.swift
      ├── KeychainHelper.swift
      ├── AppSettings.swift
      ├── HotkeyManager.swift
      ├── MenuBarView.swift
      └── Info.plist
  ```

## 15. Acceptance criteria (v1 done)

- [ ] Builds & runs in Xcode 26 with a free Apple ID, no paid account.
- [ ] Pressing the hotkey (default ⌃⌥Space) from any app starts recording;
      pressing again stops.
- [ ] The hotkey is configurable in Settings and persists across restarts.
- [ ] Speech is transcribed on-device; disabling network during recording does
      not prevent transcription.
- [ ] On stop, the transcript is cleaned (Apple Intelligence by default) and the
      result is copied to the clipboard automatically.
- [ ] Cleanup falls back to Claude when Apple Intelligence is unavailable and a
      key is set; the Claude model is selectable (Haiku default).
- [ ] Menu bar status clearly reflects idle / recording / cleaning / done / error.
- [ ] Claude API key entered once via Settings persists via Keychain across
      restarts; can be cleared/replaced.
- [ ] No crash on denied mic/speech permission or offline network — errors are
      surfaced, not silent.
- [ ] Audio never leaves the device in any configuration.

## 16. Open items / to verify at implementation

- Exact `FoundationModels` API surface (`SystemLanguageModel.default`,
  `LanguageModelSession` init with `instructions:`, `respond(to:).content`,
  availability enum cases) — verify against current Apple docs before coding.
- Per-model `thinking` handling if a non-Haiku model is ever sent: we send no
  `thinking` field (works for all; Sonnet 5 runs adaptive, Fable always-on —
  acceptable for an explicit opt-in). Revisit only if latency is a problem.
- Whether to auto-return from `done` to `idle` after a fixed delay vs. keep the
  last result visible until next use (default: auto-return ~4s, last result
  still shown in popover).
