# Volt Whispr — ASR Upgrade: SpeechTranscriber + Custom Vocabulary

**Date:** 2026-07-09
**Status:** Approved (design)
**Supersedes the ASR portion of:** `2026-07-08-volt-whispr-design.md`

## Problem

Transcription accuracy is poor on technical/domain speech. Confirmed from runtime logs (not a hypothesis):

- **Audio capture is already optimal.** Every recording logged `input format sampleRate=48000.0 channels=1`, captured from the built-in "MacBook Pro Microphone" (Apple, 48–96 kHz), fed to the recognizer at its native format with no downsampling. This is *not* a microphone or capture-quality problem.
- **The legacy recognizer mangles domain vocabulary.** The raw transcript (before any cleanup) contained:
  - `"for FI, NO, UK, DE, and CA"` → **`"4FINOUKDENCA"`** (spelled region codes collapse; "for" → "4")
  - `"downstream"` → **`"dungeon"`**
- **Cleanup cannot recover this.** The cleanup model formats faithfully what it is given; it never hears the audio, so it cannot reconstruct `FI, NO, UK, DE, CA` from `FINOUKDENCA`. Prompt tuning does not help.

Root cause: we use `SFSpeechRecognizer` (Apple's **legacy** on-device ASR), which has a weak language model for spelled acronyms and uncommon jargon and offers no practical vocabulary biasing in our configuration.

## Goal

Replace the legacy recognizer with a materially more accurate **on-device** engine, and give the recognizer **domain-vocabulary context** so it stops mis-hearing the user's recurring terms. Preserve the "audio never leaves the Mac" guarantee.

## Chosen approach

Adopt Apple's new **`SpeechAnalyzer` / `SpeechTranscriber`** engine (Speech framework, macOS 26 — the same tech behind system transcription in Notes/Voice Memos), and feed it a user-maintained **custom vocabulary** via `AnalysisContext.contextualStrings` (and, where it adds value, `SFCustomLanguageModelData`).

### Alternatives considered

- **WhisperKit (on-device Whisper via Core ML)** — excellent accuracy, but adds a large Swift-package dependency and a hundreds-of-MB-to-GB model download, with slower cold-start. Rejected as heavier than needed given a capable first-party engine now exists. Remains the escalation path if SpeechTranscriber proves insufficient on the hardest acronyms.
- **Cloud ASR (Whisper API / Deepgram / AssemblyAI)** — best raw accuracy, but sends audio off-device, needs network + an API key, and breaks the on-device privacy promise. Rejected for the default path.

### Why SpeechTranscriber wins here

On-device (privacy preserved), zero new dependencies (in the OS we already require), more accurate on long-form/technical speech than `SFSpeechRecognizer`, and — decisively for this bug — **native custom-vocabulary support**.

## Verified API surface (macOS 26.5 SDK)

Checked against `Speech.framework` `.swiftinterface`, all gated `@available(macOS 26.0, *)`:

- `actor SpeechAnalyzer` — `init(modules:options:)`, `start(inputSequence:)`, `finalizeAndFinishThroughEndOfInput()`, `cancelAndFinishNow()`, `setContext(_:)`, `static bestAvailableAudioFormat(compatibleWith:)`.
- `class SpeechTranscriber : SpeechModule` — `init(locale:preset:)` (e.g. `.progressiveTranscription`), `var results: some Sendable & AsyncSequence<Result, any Error>`, `static isAvailable`, `static supportedLocales`, `static installedLocales`.
- `struct AnalyzerInput` — `init(buffer: AVAudioPCMBuffer)` — wraps our tap buffers.
- `class AssetInventory` — `status(forModules:)`, `assetInstallationRequest(supporting:)` (`ProgressReporting`), `reserve(locale:)` / `release(reservedLocale:)`, `installedLocales`.
- `AnalysisContext.contextualStrings: [ContextualStringsTag: [String]]`; `SFCustomLanguageModelData` with `PhraseCount` (weighted phrases) and `CustomPronunciation`.

Exact `Result` field access (text `AttributedString`, volatile-vs-final semantics) and the precise `SFCustomLanguageModelData` insertion receiver will be re-verified against the SDK during implementation (same discipline used for Foundation Models).

## Architecture

**The `SpeechDictating` protocol boundary stays identical** — `requestPermissions()`, `startRecording()`, `finishRecording() async throws -> String`, `var audioLevelHandler`. Consequences:

- `DictationController`, the waveform pill (`RecordingIndicator`), and all 29 existing tests are untouched.
- Only the concrete engine changes: **new `SpeechTranscriberEngine`** replaces `SpeechDictationEngine` as the production conformer. The legacy file is removed (clean swap, no dual-path — YAGNI).

### Components

1. **`SpeechTranscriberEngine`** (`SpeechDictating`) — owns the `AVAudioEngine`, the `SpeechAnalyzer` + `SpeechTranscriber`, the audio `AsyncStream`, and the results-consumer `Task`. Emits RMS levels via `audioLevelHandler` exactly as today.
2. **`SpeechModelProvisioner`** — wraps `AssetInventory`: reports whether en-US is installed, and drives a download (`assetInstallationRequest`) with progress when it isn't. Isolated so its policy is testable and the engine stays focused.
3. **`VocabularyStore`** — the user's custom words/phrases (persisted, e.g. UserDefaults). Produces the `contextualStrings` array for the analyzer and the term list for the cleanup prompt. Pure and testable.

### Data flow

```
mic → AVAudioEngine tap ──► RMS → audioLevelHandler → waveform (unchanged)
                          └► AVAudioConverter (to bestAvailableAudioFormat, if needed)
                              → AnalyzerInput(buffer:) → AsyncStream ──► SpeechAnalyzer.start(inputSequence:)
                                                                          │
                          transcriber.results (AsyncSequence) ◄──────────┘
                              → accumulate finalized text → latestTranscript
```

- `startRecording()`: ensure model installed → build transcriber (locale en-US, `AnalysisContext` seeded with the vocabulary) + analyzer → start audio + input stream → spawn the results-consumer `Task`.
- `finishRecording()`: finish the input stream → `analyzer.finalizeAndFinishThroughEndOfInput()` → await the final result → return the transcript. Same throwing contract we have today (empty + terminal-error ⇒ throw).

### First-run model download

On `startRecording()` (or lazily on first use), check `AssetInventory.installedLocales` / `status(forModules:)`. If en-US is absent, run `assetInstallationRequest(supporting:)` and surface a one-time **"Downloading speech model…"** state in the pill (the request is `ProgressReporting`). The download fetches the *model*, not audio — the on-device privacy guarantee is intact. Likely side benefit: the new engine uses its own assets, so the legacy "enable macOS Dictation (kLSRErrorDomain #201)" requirement should disappear — to be confirmed on-device.

### Custom vocabulary

- **Storage/UI:** a Settings text area ("Custom words & phrases," one entry per line), persisted via `VocabularyStore`.
- **Into recognition:** the terms populate `AnalysisContext.contextualStrings[.general]`, biasing the transcriber toward them. Optionally promote high-value multi-word terms to `SFCustomLanguageModelData` `PhraseCount`s if contextual strings prove insufficient.
- **Into cleanup:** the same term list is appended to the cleanup prompt as "known terms that may appear," so a capable cleanup model (Claude) can also repair any residual garbling.
- This is the direct remedy for the `FINOUKDENCA` / `dungeon` failures.

### Concurrency

`SpeechAnalyzer` is an `actor` and `results` is a `Sendable` `AsyncSequence` — structurally cleaner than the old completion-handler model. Plan: the results-consumer `Task` reads the sequence off-actor and hops to `@MainActor` only to update engine state, mirroring the isolation approach already proven in `finishRecording()`. Given prior Swift 6 isolation traps (framework callbacks inheriting `@MainActor`), isolation will be designed explicitly, not assumed.

### Error handling

New `EngineError` cases: `modelUnavailable` (locale unsupported), `modelDownloadFailed(String)`, plus the existing `recognizerUnavailable` / `recognitionFailed`. `DictationController.message(for:)` gains user-facing strings (e.g. "The speech model couldn't be downloaded — check your connection and try again."). The `dictationDisabled` case is retained until on-device testing confirms the new engine no longer needs it.

### Testing

- Protocol + mocks unchanged ⇒ the 29 controller/cleanup tests stay green.
- New unit tests for the pure pieces: `VocabularyStore` (parse/persist/emit contextual strings) and `SpeechModelProvisioner` policy (installed → no download; absent → requests install) behind a small protocol seam over `AssetInventory`.
- The engine itself is hardware/model-dependent; validated by a **live accuracy re-test** on the exact failing sentence ("…for FI, NO, UK, DE, and CA repositories… hub and spoke downstream registration…") with the vocabulary loaded, comparing raw transcript before/after.

## Out of scope (YAGNI)

- Multiple locales / language switching (en-US only, as today).
- WhisperKit and cloud ASR (documented as the escalation path only).
- Per-app or context-aware vocabularies (single global list).
- Time-indexed/alternative results, diarization.

## Migration / rollout

1. **Establish a clean baseline first:** commit the current working-but-uncommitted changes (guardrail→Claude fallback, key Test & Save + dynamic models, Keychain no-prompt fix, smart-cleanup prompts). Temporary `AppLog` debug logging stays through this feature (it is the accuracy-measurement tool) and is stripped at the end.
2. Implement `SpeechTranscriberEngine` + provisioner + vocabulary behind the stable `SpeechDictating` seam; delete `SpeechDictationEngine`.
3. Wire the vocabulary Settings UI and the cleanup-prompt term injection.
4. Live accuracy re-test; then strip debug logging and commit the feature.
