# Volt Whispr — Product Requirements Document

## 1. Overview

Volt Whispr is a macOS menu bar utility for personal, local voice dictation.
The user presses a global hotkey, speaks, and the app transcribes the speech
on-device, sends the raw transcript to the Claude API for cleanup and
formatting, and places the polished result on the clipboard — ready to paste
into any app.

This is a single-user, personal-use tool. It is not intended for App Store
distribution.

## 2. Background & Motivation

Typing long, detailed prompts and messages is slow. Tools like Wispr Flow
solve this with a two-stage pipeline: fast speech-to-text, followed by an
LLM pass that cleans up filler words and formats the result for context. This
PRD describes a from-scratch version of that pipeline built entirely around
Apple's on-device Speech framework and the Anthropic API, with a hard
requirement that audio never leaves the user's Mac.

## 3. Goals

- Press a global hotkey anywhere on macOS to start/stop dictation.
- Transcribe speech to text entirely on-device (no audio sent anywhere).
- Send only the plain-text transcript to Claude for cleanup and formatting.
- Automatically copy the cleaned result to the system clipboard.
- Store the Anthropic API key securely (Keychain), never in plaintext.
- Run as a lightweight menu bar app with no Dock icon.

## 4. Non-Goals (v1)

- No App Store distribution, notarization, or code signing beyond a free
  Apple ID / Personal Team.
- No multi-language support (English only for v1).
- No persistent history/database of past dictations.
- No configurable hotkey UI (hardcoded default in v1).
- No streaming/live-typing into the focused text field — the cleaned result
  goes to the clipboard, the user pastes manually.
- No support for non-Anthropic cleanup providers.

## 5. Users

Single user (the developer), running the app locally on their own Mac for
everyday dictation: emails, Slack messages, notes, prompts to other tools.

## 6. User Stories

1. As a user, I want to press ⌘⇧D, speak a sentence, press ⌘⇧D again, and
   have a cleaned-up version of what I said sitting on my clipboard.
2. As a user, I want to see a menu bar icon that clearly shows whether the
   app is idle, listening, or cleaning up text, so I know when it's safe to
   paste.
3. As a user, I want to enter my Anthropic API key once, in a settings
   panel, and have it stored securely — not in a plaintext file.
4. As a user, I want confidence that my raw audio never leaves my machine —
   only the transcribed text is sent out, and only to Anthropic's API.

## 7. Functional Requirements

### 7.1 Recording & Hotkey
- A global hotkey (default: ⌘⇧D) toggles recording on/off from anywhere in
  macOS, even when the app isn't focused.
- Starting recording begins capturing microphone audio via `AVAudioEngine`.
- Stopping recording ends capture and finalizes the transcript.

### 7.2 Speech-to-Text
- Uses `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`.
- Must gracefully handle the case where on-device recognition is
  unavailable (surface a clear error state; do not silently fall back to
  server-based recognition without the user knowing).
- Partial results may be tracked internally, but only the final transcript
  is sent onward for cleanup.

### 7.3 Claude Cleanup
- On stop, the raw transcript is sent to the Anthropic Messages API
  (`https://api.anthropic.com/v1/messages`) using model
  `claude-haiku-4-5-20251001`.
- System prompt instructs the model to remove filler words and false
  starts, fix punctuation/capitalization, and never alter meaning or add
  content.
- Network errors, missing API key, or API errors must surface as a visible
  error state in the menu bar UI — never fail silently.

### 7.4 Clipboard
- On successful cleanup, the result is written to `NSPasteboard.general`
  as plain string content.
- The last cleaned result is also shown (truncated) in the menu bar popover
  for quick visual confirmation.

### 7.5 Settings / API Key Management
- A settings section (within the menu bar popover) lets the user paste in
  and save their Anthropic API key.
- The key is stored in the macOS Keychain via `Security` framework calls —
  never in `UserDefaults`, a plist, or any plaintext file.
- The user can clear/replace the stored key.

### 7.6 Menu Bar UI
- Lives entirely in the menu bar via SwiftUI's `MenuBarExtra` — no Dock
  icon, no main window (`LSUIElement = YES`).
- Status indicator reflects one of: idle, recording, cleaning up, done,
  error (with a short message).
- Displays the current/default hotkey so the user doesn't have to remember
  it from documentation.

## 8. Non-Functional Requirements

### 8.1 Privacy & Local-First
- Audio data must never be transmitted off the device at any point.
- Only the final plain-text transcript is sent to Anthropic's API, and
  only after the user has stopped recording.
- No analytics, telemetry, or crash reporting to third parties in v1.

### 8.2 Performance
- Recording should start within ~200ms of the hotkey press (perceived as
  instant).
- Cleanup round-trip (API call) should typically complete in a few seconds
  given Haiku's latency profile; the UI must show a "cleaning up" state so
  the delay is never mistaken for a hang.

### 8.3 Security
- API key lives only in Keychain, scoped to this app's service identifier.
- No hardcoded secrets in source.

### 8.4 Reliability
- The app must not crash if the microphone is unavailable, permissions are
  denied, or the network is unreachable — all of these are expected,
  recoverable error states.

## 9. Technical Architecture

### 9.1 Tech Stack
- Swift + SwiftUI, macOS 13+ (for `MenuBarExtra`).
- `AVFoundation` for audio capture.
- `Speech` framework for on-device transcription.
- `Carbon` (`RegisterEventHotKey`) for the global hotkey — no external
  dependencies required.
- `Security` framework for Keychain storage.
- `URLSession` for the single outbound network call to Anthropic.

### 9.2 Pipeline

```
Mic capture (AVAudioEngine)
        │
        ▼
On-device STT (SFSpeechRecognizer, requiresOnDeviceRecognition = true)
        │  (plain text transcript only)
        ▼
Claude API cleanup (claude-haiku-4-5-20251001)
        │  (cleaned text)
        ▼
Clipboard (NSPasteboard)
```

Everything above the Claude API step happens entirely on the user's Mac.
The single network boundary is the transcript-out / cleaned-text-in call to
`api.anthropic.com`.

### 9.3 Component Breakdown

| File | Responsibility |
|---|---|
| `DictationApp.swift` | App entry point, `MenuBarExtra` scene |
| `DictationController.swift` | Orchestrates hotkey → record → cleanup → clipboard; owns app state |
| `SpeechDictationEngine.swift` | Mic capture + on-device transcription |
| `ClaudeCleanupService.swift` | Anthropic API call for cleanup |
| `KeychainHelper.swift` | Secure API key storage/retrieval |
| `HotkeyManager.swift` | Global hotkey registration (Carbon) |
| `MenuBarView.swift` | SwiftUI popover UI: status, last result, settings |

Reference drafts of `DictationApp.swift`, `SpeechDictationEngine.swift`, and
`ClaudeCleanupService.swift` are included alongside this PRD. They were
written outside of Xcode and have **not been compiled or run** — treat them
as a starting point to verify, not as finished code. `DictationController`,
`KeychainHelper`, `HotkeyManager`, and `MenuBarView` still need to be
written from scratch, following the responsibilities above and the earlier
conversation in this thread.

### 9.4 Permissions & Entitlements
- `Info.plist`:
  - `NSMicrophoneUsageDescription` — required for mic access.
  - `NSSpeechRecognitionUsageDescription` — required for on-device speech
    recognition.
  - `LSUIElement = YES` — hides the Dock icon; menu-bar-only app.
- No App Sandbox entitlements are strictly required for a personal,
  non-distributed build, but if sandboxing is enabled, the audio-input
  entitlement will be needed.
- Code signing: free Apple ID / Personal Team is sufficient (see prior
  discussion — no paid Apple Developer Program needed for local, personal
  use).

## 10. Project Structure (target)

```
volt-whispr/
├── VoltWhispr.xcodeproj
└── VoltWhispr/
    ├── DictationApp.swift
    ├── DictationController.swift
    ├── SpeechDictationEngine.swift
    ├── ClaudeCleanupService.swift
    ├── KeychainHelper.swift
    ├── HotkeyManager.swift
    ├── MenuBarView.swift
    └── Info.plist
```

## 11. Acceptance Criteria / Definition of Done

- [ ] Project builds and runs in Xcode with a free Apple ID, no paid
      developer account.
- [ ] Pressing the default hotkey from any app starts recording; pressing
      it again stops recording.
- [ ] Speech is transcribed on-device; disabling network access during
      recording does not prevent transcription (only cleanup requires
      network).
- [ ] On stop, the raw transcript is sent to Claude and a cleaned version
      is copied to the clipboard automatically.
- [ ] Menu bar icon/status clearly reflects idle / recording / cleaning up
      / done / error.
- [ ] API key can be entered once via the settings UI and persists across
      app restarts via Keychain.
- [ ] No crash on denied microphone/speech permissions or offline network
      — errors are surfaced, not silent.

## 12. Future Considerations (explicitly out of scope for v1)

- Configurable hotkey.
- Multi-language dictation.
- Direct-insert into the focused text field instead of clipboard-only.
- History of past dictations.
- Support for alternate cleanup styles (e.g. "formal email" vs "Slack
  message" presets).

## 13. Open Questions

- Should the default hotkey (⌘⇧D) be checked against common system/app
  shortcut conflicts before finalizing?
- Should there be a fallback behavior if on-device recognition is
  unavailable for the user's language/OS version (error out vs. prompt to
  use server-based recognition)?

## 14. Handoff Notes for Claude Code

- Create a new directory named `volt-whispr` and set up a new macOS
  SwiftUI app target (`VoltWhispr`) inside it.
- Use this PRD as the source of truth for requirements.
- The three attached reference `.swift` files are unverified drafts —
  compile them, fix whatever breaks, and treat their structure/intent as
  the guide rather than copying them verbatim if something doesn't work.
- Build out the remaining components (`DictationController`,
  `KeychainHelper`, `HotkeyManager`, `MenuBarView`) per the responsibilities
  described in section 9.3.
- Confirm each acceptance criterion in section 11 before considering v1
  complete.
